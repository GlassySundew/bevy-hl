//! Bevy ECS core for the HashLink bridge.
//!
//! Bevy stores either pointer-free HashLink payloads or stable GC root slots.

use std::{
    alloc::Layout,
    collections::HashMap,
    ffi::{CStr, c_char, c_void},
    sync::{Arc, OnceLock},
};

use bevy_ecs::{
    component::{ComponentCloneBehavior, ComponentDescriptor, ComponentId, StorageType},
    entity::Entity,
    prelude::World,
    ptr::OwningPtr,
    query::{QueryBuilder, QueryState},
    relationship::RelationshipAccessorInitializer,
};

pub const BRIDGE_VERSION: u32 = 8;
pub const COMPONENT_INSERT_FAILED: u32 = 0;
pub const COMPONENT_INSERTED: u32 = 1;
pub const COMPONENT_INSERT_DUPLICATE: u32 = 2;

#[cfg(not(test))]
unsafe extern "C" {
    fn bevy_hl_root_release(root: *mut c_void);
}

#[cfg(test)]
unsafe fn bevy_hl_root_release(_root: *mut c_void) {}

unsafe fn drop_haxe_root(ptr: OwningPtr<'_>) {
    // SAFETY: Only rooted components register this destructor.
    let root = unsafe { ptr.read::<*mut c_void>() };
    if !root.is_null() {
        // SAFETY: The slot was allocated and rooted by bevy_hl_root_create and
        // ownership was transferred to this component.
        unsafe { bevy_hl_root_release(root) };
    }
}

pub struct BridgeWorld {
    world: World,
    components: Vec<Option<BridgeComponent>>,
    entities: HashMap<u32, Entity>,
    entity_handles: HashMap<Entity, u32>,
    next_entity_handle: u32,
    relations: Vec<RelationPair>,
}

#[derive(Clone, Copy)]
struct ComponentStorage {
    id: ComponentId,
    type_tag: usize,
}

struct BridgeComponent {
    storage: ComponentStorage,
    name: String,
    sparse: bool,
}

#[repr(C)]
pub struct ComponentValue {
    data: *mut c_void,
    type_tag: usize,
}

impl ComponentStorage {
    fn read(self, world: &World, entity: Entity) -> Option<ComponentValue> {
        let ptr = world.get_by_id(entity, self.id)?;
        let data = if self.type_tag == 0 {
            // SAFETY: Rooted components contain an opaque root-slot pointer.
            unsafe { *ptr.deref::<*mut c_void>() }
        } else {
            ptr.as_ptr().cast()
        };
        Some(ComponentValue {
            data,
            type_tag: self.type_tag,
        })
    }
}

struct RelationPair {
    name: String,
    source: ComponentId,
    target: ComponentId,
    haxe_source: Option<ComponentId>,
}

unsafe fn drop_relation_target(ptr: OwningPtr<'_>) {
    // SAFETY: Relation targets use exactly this Vec<Entity> layout.
    drop(unsafe { ptr.read::<Vec<Entity>>() });
}

unsafe fn relation_target_iter<'a>(
    ptr: bevy_ecs::ptr::Ptr<'a>,
) -> Box<dyn Iterator<Item = Entity> + 'a> {
    // SAFETY: This accessor is registered only for Vec<Entity> target components.
    Box::new(unsafe { ptr.deref::<Vec<Entity>>() }.iter().copied())
}

impl BridgeWorld {
    fn new() -> Self {
        Self {
            world: World::new(),
            components: Vec::new(),
            entities: HashMap::new(),
            entity_handles: HashMap::new(),
            next_entity_handle: 1,
            relations: Vec::new(),
        }
    }

    fn component_id(&self, raw: u32) -> Option<ComponentId> {
        self.component_storage(raw).map(|storage| storage.id)
    }

    fn component_storage(&self, raw: u32) -> Option<ComponentStorage> {
        self.components
            .get(raw as usize)?
            .as_ref()
            .map(|component| component.storage)
    }

    fn entity(&self, handle: u32) -> Option<Entity> {
        self.entities.get(&handle).copied()
    }
}

fn relation_parent(world: &World, child: Entity, source: ComponentId) -> Option<Entity> {
    let ptr = world.get_by_id(child, source)?;
    // SAFETY: Relation sources use exactly the Entity layout.
    Some(unsafe { *ptr.deref::<Entity>() })
}

fn relation_children(world: &World, parent: Entity, target: ComponentId) -> Option<&Vec<Entity>> {
    let ptr = world.get_by_id(parent, target)?;
    // SAFETY: Relation targets use exactly the Vec<Entity> layout.
    Some(unsafe { ptr.deref::<Vec<Entity>>() })
}

fn unlink_relation(world: &mut World, child: Entity, pair: &RelationPair) -> bool {
    let Some(parent) = relation_parent(world, child, pair.source) else {
        return false;
    };
    if let Ok(mut parent_mut) = world.get_entity_mut(parent) {
        if let Ok(mut ptr) = parent_mut.get_mut_by_id(pair.target) {
            // SAFETY: Relation targets use exactly the Vec<Entity> layout.
            let children = unsafe { ptr.as_mut().deref_mut::<Vec<Entity>>() };
            children.retain(|item| *item != child);
            if children.is_empty() {
                parent_mut.remove_by_id(pair.target);
            }
        }
    }
    if let Ok(mut child_mut) = world.get_entity_mut(child) {
        child_mut.remove_by_id(pair.source);
    }
    true
}

pub struct BridgeQuery {
    state: QueryState<Entity>,
    required: Vec<ComponentStorage>,
    entities: Vec<u32>,
}

fn refresh_query(world: &BridgeWorld, query: &mut BridgeQuery) {
    query.state.update_archetypes(&world.world);
    query.entities.clear();
    query.entities.extend(
        query
            .state
            .iter(&world.world)
            .filter_map(|entity| world.entity_handles.get(&entity).copied()),
    );
}

fn world_mut<'a>(world: *mut BridgeWorld) -> Option<&'a mut BridgeWorld> {
    // SAFETY: All callers are serialized on the HashLink thread. The C wrapper
    // owns the Box and nulls its pointer on disposal.
    unsafe { world.as_mut() }
}

#[unsafe(no_mangle)]
pub extern "C" fn bevy_rs_bridge_version() -> u32 {
    BRIDGE_VERSION
}

#[unsafe(no_mangle)]
pub extern "C" fn bevy_rs_world_new() -> *mut BridgeWorld {
    Box::into_raw(Box::new(BridgeWorld::new()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_world_free(world: *mut BridgeWorld) {
    if !world.is_null() {
        // SAFETY: Ownership came from Box::into_raw in bevy_rs_world_new and
        // the C wrapper guarantees this is called once.
        drop(unsafe { Box::from_raw(world) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_world_clear_trackers(world: *mut BridgeWorld) {
    if let Some(world) = world_mut(world) {
        world.world.clear_trackers();
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_component_register(
    world: *mut BridgeWorld,
    bridge_id: u32,
    name: *const c_char,
    sparse: bool,
    type_tag: usize,
    size: usize,
    alignment: usize,
) -> i32 {
    let Some(world) = world_mut(world) else {
        return -1;
    };
    if name.is_null() {
        return -1;
    }

    // SAFETY: The C wrapper passes a temporary NUL-terminated UTF-8 string.
    let Ok(name) = unsafe { CStr::from_ptr(name) }.to_str() else {
        return -1;
    };
    if let Some(Some(existing)) = world.components.get(bridge_id as usize) {
        return if existing.name == name
            && existing.sparse == sparse
            && existing.storage.type_tag == type_tag
        {
            bridge_id as i32
        } else {
            -2
        };
    }
    let layout = if type_tag == 0 {
        Layout::new::<*mut c_void>()
    } else {
        let Ok(layout) = Layout::from_size_align(size, alignment) else {
            return -1;
        };
        layout
    };
    let drop = (type_tag == 0).then_some(drop_haxe_root as unsafe fn(OwningPtr<'_>));

    let storage = if sparse {
        StorageType::SparseSet
    } else {
        StorageType::Table
    };
    // SAFETY: Values are pointer-free payloads or opaque root tokens.
    // The C bridge validates the payload layout before registration.
    let descriptor = unsafe {
        ComponentDescriptor::new_with_layout(
            name.to_owned(),
            storage,
            layout,
            drop,
            true,
            ComponentCloneBehavior::Ignore,
            None,
        )
    };
    let id = world.world.register_component_with_descriptor(descriptor);
    let required_len = bridge_id as usize + 1;
    if world.components.len() < required_len {
        world.components.resize_with(required_len, || None);
    }
    world.components[bridge_id as usize] = Some(BridgeComponent {
        storage: ComponentStorage { id, type_tag },
        name: name.to_owned(),
        sparse,
    });
    bridge_id as i32
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_spawn(world: *mut BridgeWorld) -> u32 {
    let Some(world) = world_mut(world) else {
        return u32::MAX;
    };
    let entity = world.world.spawn_empty().id();
    let handle = world.next_entity_handle;
    world.next_entity_handle = world.next_entity_handle.checked_add(1).unwrap_or(1);
    world.entities.insert(handle, entity);
    world.entity_handles.insert(entity, handle);
    handle
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_entity_exists(world: *mut BridgeWorld, handle: u32) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let Some(entity) = world.entity(handle) else {
        return false;
    };
    world.world.get_entity(entity).is_ok()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_entity_generation(world: *mut BridgeWorld, handle: u32) -> u32 {
    let Some(world) = world_mut(world) else {
        return u32::MAX;
    };
    let Some(entity) = world.entity(handle) else {
        return u32::MAX;
    };
    if world.world.get_entity(entity).is_err() {
        return u32::MAX;
    }
    entity.generation().to_bits()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_despawn(world: *mut BridgeWorld, handle: u32) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let Some(entity) = world.entity(handle) else {
        return false;
    };
    if world.world.get_entity(entity).is_err() {
        return false;
    }
    for pair in &world.relations {
        unlink_relation(&mut world.world, entity, pair);
        let children = relation_children(&world.world, entity, pair.target)
            .cloned()
            .unwrap_or_default();
        for child in children {
            unlink_relation(&mut world.world, child, pair);
            if let Some(component) = pair.haxe_source
                && let Ok(mut child_mut) = world.world.get_entity_mut(child)
            {
                child_mut.remove_by_id(component);
            }
        }
    }
    world.entities.remove(&handle);
    world.entity_handles.remove(&entity);
    world.world.despawn(entity)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_relation_register(
    world: *mut BridgeWorld,
    name: *const c_char,
) -> i32 {
    let Some(world) = world_mut(world) else {
        return -1;
    };
    if name.is_null() {
        return -1;
    }
    // SAFETY: C provides a null-terminated UTF-8 component name.
    let Ok(name) = (unsafe { CStr::from_ptr(name) }).to_str() else {
        return -1;
    };
    if let Some(index) = world.relations.iter().position(|pair| pair.name == name) {
        return index as i32;
    }
    if world.relations.len() >= i32::MAX as usize {
        return -1;
    }
    let source_slot = Arc::new(OnceLock::new());
    let target_slot = Arc::new(OnceLock::new());
    let target_lookup = Arc::clone(&target_slot);
    let source_lookup = Arc::clone(&source_slot);
    // SAFETY: Every source insertion uses Entity; every target insertion uses Vec<Entity>.
    let source_descriptor = unsafe {
        ComponentDescriptor::new_with_layout(
            format!("{name}::Relationship"),
            StorageType::Table,
            Layout::new::<Entity>(),
            None,
            false,
            ComponentCloneBehavior::Ignore,
            Some(RelationshipAccessorInitializer::Relationship {
                entity_field_offset: 0,
                linked_spawn: false,
                allow_self_referential: false,
                relationship_target_getter: Arc::new(move |_| target_lookup.get().copied()),
            }),
        )
    };
    let target_descriptor = unsafe {
        ComponentDescriptor::new_with_layout(
            format!("{name}::RelationshipTarget"),
            StorageType::Table,
            Layout::new::<Vec<Entity>>(),
            Some(drop_relation_target),
            true,
            ComponentCloneBehavior::Ignore,
            Some(RelationshipAccessorInitializer::RelationshipTarget {
                iter: relation_target_iter,
                linked_spawn: false,
                allow_self_referential: false,
                relationship_getter: Arc::new(move |_| source_lookup.get().copied()),
            }),
        )
    };
    let source = world
        .world
        .register_component_with_descriptor(source_descriptor);
    let _ = source_slot.set(source);
    let target = world
        .world
        .register_component_with_descriptor(target_descriptor);
    let _ = target_slot.set(target);
    let index = world.relations.len() as i32;
    world.relations.push(RelationPair {
        name: name.to_owned(),
        source,
        target,
        haxe_source: None,
    });
    index
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_relation_bind(
    world: *mut BridgeWorld,
    kind: u32,
    bridge_id: u32,
) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let Some(component) = world.component_id(bridge_id) else {
        return false;
    };
    let Some(pair) = world.relations.get_mut(kind as usize) else {
        return false;
    };
    if pair
        .haxe_source
        .is_some_and(|existing| existing != component)
    {
        return false;
    }
    pair.haxe_source = Some(component);
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_relation_set(
    world: *mut BridgeWorld,
    kind: u32,
    child: u32,
    parent: u32,
) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let Some(pair) = world.relations.get(kind as usize) else {
        return false;
    };
    if pair.haxe_source.is_none() {
        return false;
    }
    let (Some(child), Some(parent)) = (world.entity(child), world.entity(parent)) else {
        return false;
    };
    if child == parent
        || world.world.get_entity(child).is_err()
        || world.world.get_entity(parent).is_err()
    {
        return false;
    }
    if relation_parent(&world.world, child, pair.source) == Some(parent) {
        return true;
    }
    unlink_relation(&mut world.world, child, pair);
    OwningPtr::make(parent, |ptr| {
        // SAFETY: Source descriptor has Entity layout.
        unsafe { world.world.entity_mut(child).insert_by_id(pair.source, ptr) };
    });
    if let Ok(mut parent_mut) = world.world.get_entity_mut(parent) {
        if let Ok(mut ptr) = parent_mut.get_mut_by_id(pair.target) {
            // SAFETY: Target descriptor has Vec<Entity> layout.
            let children = unsafe { ptr.as_mut().deref_mut::<Vec<Entity>>() };
            children.push(child);
        } else {
            OwningPtr::make(vec![child], |ptr| {
                // SAFETY: Target descriptor has Vec<Entity> layout.
                unsafe { parent_mut.insert_by_id(pair.target, ptr) };
            });
        }
    }
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_relation_remove(
    world: *mut BridgeWorld,
    kind: u32,
    child: u32,
) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let Some(pair) = world.relations.get(kind as usize) else {
        return false;
    };
    let Some(child) = world.entity(child) else {
        return false;
    };
    unlink_relation(&mut world.world, child, pair)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_relation_parent(
    world: *mut BridgeWorld,
    kind: u32,
    child: u32,
) -> u32 {
    let Some(world) = world_mut(world) else {
        return u32::MAX;
    };
    let (Some(pair), Some(child)) = (world.relations.get(kind as usize), world.entity(child))
    else {
        return u32::MAX;
    };
    relation_parent(&world.world, child, pair.source)
        .and_then(|entity| world.entity_handles.get(&entity).copied())
        .unwrap_or(u32::MAX)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_relation_count(
    world: *mut BridgeWorld,
    kind: u32,
    parent: u32,
) -> i32 {
    let Some(world) = world_mut(world) else {
        return -1;
    };
    let (Some(pair), Some(parent)) = (world.relations.get(kind as usize), world.entity(parent))
    else {
        return -1;
    };
    if world.world.get_entity(parent).is_err() {
        return -1;
    }
    relation_children(&world.world, parent, pair.target)
        .map(|children| children.len().min(i32::MAX as usize) as i32)
        .unwrap_or(0)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_relation_fill(
    world: *mut BridgeWorld,
    kind: u32,
    parent: u32,
    out: *mut u32,
    len: usize,
) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let (Some(pair), Some(parent)) = (world.relations.get(kind as usize), world.entity(parent))
    else {
        return false;
    };
    if world.world.get_entity(parent).is_err() {
        return false;
    }
    let children = relation_children(&world.world, parent, pair.target);
    let count = children.map_or(0, Vec::len);
    if len != count || (len > 0 && out.is_null()) {
        return false;
    }
    if let Some(children) = children {
        // SAFETY: C provides exactly len writable u32 slots.
        let out = unsafe { std::slice::from_raw_parts_mut(out, len) };
        for (slot, child) in out.iter_mut().zip(children) {
            let Some(handle) = world.entity_handles.get(child) else {
                return false;
            };
            *slot = *handle;
        }
    }
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_component_insert(
    world: *mut BridgeWorld,
    handle: u32,
    component: u32,
    data: *mut c_void,
    type_tag: usize,
    reject_duplicate: bool,
) -> u32 {
    let Some(world) = world_mut(world) else {
        return COMPONENT_INSERT_FAILED;
    };
    let (Some(entity), Some(storage)) = (world.entity(handle), world.component_storage(component))
    else {
        return COMPONENT_INSERT_FAILED;
    };
    if storage.type_tag != type_tag || data.is_null() {
        return COMPONENT_INSERT_FAILED;
    }
    let Ok(mut entity_mut) = world.world.get_entity_mut(entity) else {
        return COMPONENT_INSERT_FAILED;
    };
    if reject_duplicate && entity_mut.contains_id(storage.id) {
        return COMPONENT_INSERT_DUPLICATE;
    }

    if type_tag == 0 {
        OwningPtr::make(data, |ptr| {
            // SAFETY: This component stores a root pointer and owns it after insertion.
            unsafe { entity_mut.insert_by_id(storage.id, ptr) };
        });
    } else {
        // SAFETY: C provides a unique, aligned scratch copy with the registered
        // layout. Bevy consumes its bytes and has no destructor for this layout.
        let ptr = unsafe { OwningPtr::new(std::ptr::NonNull::new_unchecked(data.cast())) };
        unsafe { entity_mut.insert_by_id(storage.id, ptr) };
    }
    COMPONENT_INSERTED
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_component_get(
    world: *mut BridgeWorld,
    handle: u32,
    component: u32,
    out: *mut ComponentValue,
) -> bool {
    let (Some(world), Some(out)) = (world_mut(world), unsafe { out.as_mut() }) else {
        return false;
    };
    let (Some(entity), Some(storage)) = (world.entity(handle), world.component_storage(component))
    else {
        return false;
    };
    let Some(value) = storage.read(&world.world, entity) else {
        return false;
    };
    *out = value;
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_component_has(
    world: *mut BridgeWorld,
    handle: u32,
    component: u32,
) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let (Some(entity), Some(id)) = (world.entity(handle), world.component_id(component)) else {
        return false;
    };
    world.world.get_by_id(entity, id).is_some()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_component_remove(
    world: *mut BridgeWorld,
    handle: u32,
    component: u32,
) -> bool {
    let Some(world) = world_mut(world) else {
        return false;
    };
    let (Some(entity), Some(component)) = (world.entity(handle), world.component_id(component))
    else {
        return false;
    };
    let Ok(mut entity_mut) = world.world.get_entity_mut(entity) else {
        return false;
    };
    if entity_mut.get_by_id(component).is_err() {
        return false;
    }
    entity_mut.remove_by_id(component);
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_new(
    world: *mut BridgeWorld,
    required: *const u32,
    required_len: usize,
    excluded: *const u32,
    excluded_len: usize,
) -> *mut BridgeQuery {
    let Some(world) = world_mut(world) else {
        return std::ptr::null_mut();
    };
    if (required_len > 0 && required.is_null()) || (excluded_len > 0 && excluded.is_null()) {
        return std::ptr::null_mut();
    }
    // SAFETY: C passes arrays containing at least the supplied lengths.
    let required = unsafe { std::slice::from_raw_parts(required, required_len) };
    // SAFETY: Same as above.
    let excluded = unsafe { std::slice::from_raw_parts(excluded, excluded_len) };

    let Some(required): Option<Vec<_>> = required
        .iter()
        .map(|id| world.component_storage(*id))
        .collect()
    else {
        return std::ptr::null_mut();
    };
    let Some(excluded): Option<Vec<_>> =
        excluded.iter().map(|id| world.component_id(*id)).collect()
    else {
        return std::ptr::null_mut();
    };

    let mut builder = QueryBuilder::<Entity>::new(&mut world.world);
    for storage in &required {
        builder.with_id(storage.id);
    }
    for id in excluded {
        builder.without_id(id);
    }
    let state = builder.build();
    let mut query = BridgeQuery {
        state,
        required,
        entities: Vec::new(),
    };
    refresh_query(world, &mut query);
    Box::into_raw(Box::new(query))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_fill_values(
    world: *mut BridgeWorld,
    query: *const BridgeQuery,
    index: i32,
    out: *mut ComponentValue,
    out_len: usize,
) -> u32 {
    if index < 0 {
        return u32::MAX;
    }
    let (Some(world), Some(query)) = (world_mut(world), unsafe { query.as_ref() }) else {
        return u32::MAX;
    };
    if out_len != query.required.len() || (out_len > 0 && out.is_null()) {
        return u32::MAX;
    }
    let Some(handle) = query.entities.get(index as usize).copied() else {
        return u32::MAX;
    };
    let Some(entity) = world.entity(handle) else {
        return u32::MAX;
    };
    if out_len == 0 {
        return handle;
    }
    // SAFETY: C owns this buffer and passes exactly out_len writable slots.
    let values = unsafe { std::slice::from_raw_parts_mut(out, out_len) };
    for (slot, storage) in values.iter_mut().zip(&query.required) {
        let Some(value) = storage.read(&world.world, entity) else {
            return u32::MAX;
        };
        *slot = value;
    }
    handle
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_column_type(
    query: *const BridgeQuery,
    column: usize,
) -> usize {
    unsafe { query.as_ref() }
        .and_then(|query| query.required.get(column))
        .map_or(0, |storage| storage.type_tag)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_borrow_column(
    world: *const BridgeWorld,
    query: *const BridgeQuery,
    column: usize,
    out: *mut *const u8,
    len: usize,
) -> bool {
    let (Some(world), Some(query)) = (unsafe { world.as_ref() }, unsafe { query.as_ref() }) else {
        return false;
    };
    let Some(storage) = query
        .required
        .get(column)
        .filter(|storage| storage.type_tag != 0)
    else {
        return false;
    };
    if query.entities.len() != len || (len > 0 && out.is_null()) {
        return false;
    }
    if len == 0 {
        return true;
    }
    // SAFETY: C supplies len writable pointer slots and freezes structural changes
    // to the originating world until the caller is finished with the column.
    let slots = unsafe { std::slice::from_raw_parts_mut(out, len) };
    for (slot, handle) in slots.iter_mut().zip(&query.entities) {
        let Some(entity) = world.entity(*handle) else {
            return false;
        };
        let Some(ptr) = world.world.get_by_id(entity, storage.id) else {
            return false;
        };
        *slot = ptr.as_ptr().cast();
    }
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_refresh(
    world: *mut BridgeWorld,
    query: *mut BridgeQuery,
) -> bool {
    let (Some(world), Some(query)) = (world_mut(world), unsafe { query.as_mut() }) else {
        return false;
    };
    refresh_query(world, query);
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_free(query: *mut BridgeQuery) {
    if !query.is_null() {
        // SAFETY: The pointer originated from Box::into_raw above and the C
        // wrapper releases it at most once.
        drop(unsafe { Box::from_raw(query) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_len(query: *const BridgeQuery) -> i32 {
    // SAFETY: The C wrapper owns the query while calling this function.
    unsafe { query.as_ref() }
        .map(|query| query.entities.len().min(i32::MAX as usize) as i32)
        .unwrap_or(0)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn bevy_rs_query_entity_at(query: *const BridgeQuery, index: i32) -> u32 {
    if index < 0 {
        return u32::MAX;
    }
    // SAFETY: The C wrapper owns the query while calling this function.
    unsafe { query.as_ref() }
        .and_then(|query| query.entities.get(index as usize).copied())
        .unwrap_or(u32::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn spawned_entity_round_trips_through_bits() {
        let mut bridge = BridgeWorld::new();
        let entity = bridge.world.spawn_empty().id();
        assert_ne!(entity.to_bits(), u64::MAX);
        assert_eq!(Entity::try_from_bits(entity.to_bits()), Some(entity));
        assert!(bridge.world.get_entity(entity).is_ok());
    }

    #[test]
    fn bridge_handle_reports_live_generation_only() {
        let mut bridge = BridgeWorld::new();
        let bridge_ptr = &mut bridge as *mut BridgeWorld;
        let handle = unsafe { bevy_rs_spawn(bridge_ptr) };
        let generation = unsafe { bevy_rs_entity_generation(bridge_ptr, handle) };
        assert_ne!(generation, u32::MAX);
        assert!(unsafe { bevy_rs_despawn(bridge_ptr, handle) });
        assert_eq!(
            unsafe { bevy_rs_entity_generation(bridge_ptr, handle) },
            u32::MAX
        );
    }

    #[test]
    fn dense_bridge_component_id_maps_to_bevy_component_id() {
        let mut bridge = BridgeWorld::new();
        let bridge_ptr = &mut bridge as *mut BridgeWorld;
        let name = CString::new("test.Position").unwrap();
        let bridge_id = 7;
        assert_eq!(
            unsafe {
                bevy_rs_component_register(bridge_ptr, bridge_id, name.as_ptr(), false, 0, 0, 0)
            },
            bridge_id as i32
        );
        assert!(bridge.component_id(bridge_id).is_some());
        assert!(bridge.component_id(0).is_none());
    }

    #[test]
    fn dynamic_insert_can_reject_duplicate_without_replacing_it() {
        let mut bridge = BridgeWorld::new();
        let bridge_ptr = &mut bridge as *mut BridgeWorld;
        let name = CString::new("test.Position").unwrap();
        let bridge_id = 7;
        unsafe {
            bevy_rs_component_register(bridge_ptr, bridge_id, name.as_ptr(), false, 0, 0, 0);
        }
        let handle = unsafe { bevy_rs_spawn(bridge_ptr) };
        let first = std::ptr::without_provenance_mut::<c_void>(1);
        let second = std::ptr::without_provenance_mut::<c_void>(2);

        assert_eq!(
            unsafe { bevy_rs_component_insert(bridge_ptr, handle, bridge_id, first, 0, true) },
            COMPONENT_INSERTED
        );
        assert_eq!(
            unsafe { bevy_rs_component_insert(bridge_ptr, handle, bridge_id, second, 0, true) },
            COMPONENT_INSERT_DUPLICATE
        );
        assert_eq!(
            {
                let mut value = ComponentValue {
                    data: std::ptr::null_mut(),
                    type_tag: 0,
                };
                assert!(unsafe {
                    bevy_rs_component_get(bridge_ptr, handle, bridge_id, &mut value)
                });
                value.data
            },
            first
        );
        assert_eq!(
            unsafe { bevy_rs_component_insert(bridge_ptr, handle, bridge_id, second, 0, false) },
            COMPONENT_INSERTED
        );
        assert_eq!(
            {
                let mut value = ComponentValue {
                    data: std::ptr::null_mut(),
                    type_tag: 0,
                };
                assert!(unsafe {
                    bevy_rs_component_get(bridge_ptr, handle, bridge_id, &mut value)
                });
                value.data
            },
            second
        );
    }

    #[test]
    fn dynamic_relationship_registers_bevy_accessors_and_detaches_on_despawn() {
        let mut bridge = BridgeWorld::new();
        let bridge_ptr = &mut bridge as *mut BridgeWorld;
        let name = CString::new("test.ItemSlotParent").unwrap();
        unsafe { bevy_rs_component_register(bridge_ptr, 3, name.as_ptr(), false, 0, 0, 0) };
        let kind = unsafe { bevy_rs_relation_register(bridge_ptr, name.as_ptr()) };
        assert!(unsafe { bevy_rs_relation_bind(bridge_ptr, kind as u32, 3) });
        let parent = unsafe { bevy_rs_spawn(bridge_ptr) };
        let child = unsafe { bevy_rs_spawn(bridge_ptr) };
        assert!(unsafe { bevy_rs_relation_set(bridge_ptr, kind as u32, child, parent) });
        let pair = &bridge.relations[kind as usize];
        assert!(
            bridge
                .world
                .components()
                .get_info(pair.source)
                .unwrap()
                .relationship_accessor()
                .is_some()
        );
        assert!(
            bridge
                .world
                .components()
                .get_info(pair.target)
                .unwrap()
                .relationship_accessor()
                .is_some()
        );
        assert_eq!(
            unsafe { bevy_rs_relation_parent(bridge_ptr, kind as u32, child) },
            parent
        );
        assert_eq!(
            unsafe { bevy_rs_relation_count(bridge_ptr, kind as u32, parent) },
            1
        );
        assert!(unsafe { bevy_rs_despawn(bridge_ptr, parent) });
        assert!(unsafe { bevy_rs_entity_exists(bridge_ptr, child) });
        assert_eq!(
            unsafe { bevy_rs_relation_parent(bridge_ptr, kind as u32, child) },
            u32::MAX
        );
    }
}
