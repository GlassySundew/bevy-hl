#define HL_NAME(n) bevy_##n

#include <hl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct BridgeWorld BridgeWorld;
typedef struct BridgeQuery BridgeQuery;

extern uint32_t bevy_rs_bridge_version(void);
extern BridgeWorld *bevy_rs_world_new(void);
extern void bevy_rs_world_free(BridgeWorld *world);
extern void bevy_rs_world_clear_trackers(BridgeWorld *world);
extern int32_t bevy_rs_component_register(BridgeWorld *world, uint32_t bridge_id, const char *name, bool sparse,
    uintptr_t type_tag, size_t size, size_t alignment);
extern uint32_t bevy_rs_spawn(BridgeWorld *world);
extern bool bevy_rs_entity_exists(BridgeWorld *world, uint32_t entity);
extern uint32_t bevy_rs_entity_generation(BridgeWorld *world, uint32_t entity);
extern bool bevy_rs_despawn(BridgeWorld *world, uint32_t entity);
extern int32_t bevy_rs_relation_register(BridgeWorld *world, const char *name);
extern bool bevy_rs_relation_bind(BridgeWorld *world, uint32_t kind, uint32_t bridge_id);
extern bool bevy_rs_relation_set(BridgeWorld *world, uint32_t kind, uint32_t child, uint32_t parent);
extern bool bevy_rs_relation_remove(BridgeWorld *world, uint32_t kind, uint32_t child);
extern uint32_t bevy_rs_relation_parent(BridgeWorld *world, uint32_t kind, uint32_t child);
extern int32_t bevy_rs_relation_count(BridgeWorld *world, uint32_t kind, uint32_t parent);
extern bool bevy_rs_relation_fill(BridgeWorld *world, uint32_t kind, uint32_t parent, uint32_t *out, size_t len);
extern uint32_t bevy_rs_component_insert(
    BridgeWorld *world,
    uint32_t entity,
    uint32_t component,
    void *data,
    uintptr_t type_tag,
    bool reject_duplicate
);
typedef struct component_value {
    void *data;
    uintptr_t type_tag;
} component_value;

extern bool bevy_rs_component_get(BridgeWorld *world, uint32_t entity, uint32_t component, component_value *out);
extern bool bevy_rs_component_has(BridgeWorld *world, uint32_t entity, uint32_t component);
extern bool bevy_rs_component_remove(BridgeWorld *world, uint32_t entity, uint32_t component);
extern BridgeQuery *bevy_rs_query_new(
    BridgeWorld *world,
    const uint32_t *required,
    size_t required_len,
    const uint32_t *excluded,
    size_t excluded_len
);
extern bool bevy_rs_query_refresh(BridgeWorld *world, BridgeQuery *query);
extern uint32_t bevy_rs_query_fill_values(
    BridgeWorld *world,
    const BridgeQuery *query,
    int32_t index,
    component_value *out,
    size_t out_len
);
extern void bevy_rs_query_free(BridgeQuery *query);
extern int32_t bevy_rs_query_len(const BridgeQuery *query);
extern uint32_t bevy_rs_query_entity_at(const BridgeQuery *query, int32_t index);

typedef struct bevy_world {
    void (*finalize)(struct bevy_world *);
    BridgeWorld *rust;
} bevy_world;

typedef struct bevy_query {
    void (*finalize)(struct bevy_query *);
    BridgeQuery *rust;
    bevy_world *world;
    component_value *values;
    size_t count;
} bevy_query;

typedef struct bevy_hl_root {
    vdynamic *value;
} bevy_hl_root;

#define _BEVY_WORLD _ABSTRACT(bevy_world)
#define _BEVY_QUERY _ABSTRACT(bevy_query)

static void bevy_world_finalize(bevy_world *world) {
    if (world != NULL && world->rust != NULL) {
        bevy_rs_world_free(world->rust);
        world->rust = NULL;
    }
}

static void bevy_query_finalize(bevy_query *query) {
    if (query != NULL && query->rust != NULL) {
        bevy_rs_query_free(query->rust);
        query->rust = NULL;
    }
    free(query->values);
    query->values = NULL;
}

static bevy_hl_root *bevy_hl_root_create(vdynamic *value) {
    bevy_hl_root *root = (bevy_hl_root *)malloc(sizeof(bevy_hl_root));
    if (root == NULL) {
        return NULL;
    }
    root->value = value;
    hl_add_root(&root->value);
    return root;
}

/* Called by the Rust component drop function. */
HL_EXPORT void bevy_hl_root_release(void *opaque) {
    bevy_hl_root *root = (bevy_hl_root *)opaque;
    if (root != NULL) {
        hl_remove_root(&root->value);
        root->value = NULL;
        free(root);
    }
}

HL_PRIM int HL_NAME(bridge_version)(void) {
    return (int)bevy_rs_bridge_version();
}

HL_PRIM bevy_world *HL_NAME(world_new)(void) {
    bevy_world *world = (bevy_world *)hl_gc_alloc_finalizer(sizeof(bevy_world));
    world->finalize = bevy_world_finalize;
    world->rust = bevy_rs_world_new();
    return world;
}

HL_PRIM void HL_NAME(world_close)(bevy_world *world) {
    bevy_world_finalize(world);
}

HL_PRIM void HL_NAME(world_clear_trackers)(bevy_world *world) {
    if (world != NULL && world->rust != NULL) {
        bevy_rs_world_clear_trackers(world->rust);
    }
}

HL_PRIM int HL_NAME(component_register)(bevy_world *world, int bridge_id, vstring *name, bool sparse) {
    if (world == NULL || world->rust == NULL || bridge_id < 0 || name == NULL) {
        return -1;
    }
    return bevy_rs_component_register(
        world->rust,
        (uint32_t)bridge_id,
        hl_to_utf8(name->bytes),
        sparse, 0, 0, 0
    );
}

/* HashLink is the authority for native sizes and alignment. */
static bool component_layout(hl_type *type, size_t *size, size_t *alignment) {
    if (type == NULL) return false;
    if (type->kind == HSTRUCT) {
        hl_runtime_obj *layout = hl_get_obj_rt(type);
        if (layout->hasPtr || layout->nbindings != 0) return false;
        *size = (size_t)layout->size;
        *alignment = layout->largest_field == 0 ? 1 : layout->largest_field;
    } else if (type->kind >= HUI8 && type->kind <= HBOOL) {
        *size = (size_t)hl_type_size(type);
        *alignment = *size;
    } else {
        return false;
    }
    return *alignment <= sizeof(uint64_t);
}

/* Scalar boxes may use libhl's type object or the module's equivalent type. */
static uintptr_t component_type_tag(hl_type *type) {
    static hl_type scalar_types[] = {
        { HVOID }, { HUI8 }, { HUI16 }, { HI32 }, { HI64 }, { HF32 }, { HF64 }, { HBOOL }
    };
    return (uintptr_t)(type->kind == HSTRUCT ? type : &scalar_types[type->kind]);
}

HL_PRIM int HL_NAME(component_register_inline)(
    bevy_world *world, int bridge_id, vstring *name, bool sparse, hl_type *type
) {
    size_t size, alignment;
    if (world == NULL || world->rust == NULL || bridge_id < 0 || name == NULL
        || !component_layout(type, &size, &alignment)) return -1;
    return bevy_rs_component_register(world->rust, (uint32_t)bridge_id, hl_to_utf8(name->bytes),
        sparse, component_type_tag(type), size, alignment);
}

HL_PRIM int HL_NAME(spawn)(bevy_world *world) {
    if (world == NULL || world->rust == NULL) {
        return -1;
    }
    return (int)bevy_rs_spawn(world->rust);
}

HL_PRIM bool HL_NAME(entity_exists)(bevy_world *world, int entity) {
    return world != NULL && world->rust != NULL
        && bevy_rs_entity_exists(world->rust, (uint32_t)entity);
}

HL_PRIM int HL_NAME(entity_generation)(bevy_world *world, int entity) {
    if (world == NULL || world->rust == NULL) {
        return -1;
    }
    return (int)bevy_rs_entity_generation(world->rust, (uint32_t)entity);
}

HL_PRIM bool HL_NAME(despawn)(bevy_world *world, int entity) {
    return world != NULL && world->rust != NULL
        && bevy_rs_despawn(world->rust, (uint32_t)entity);
}

HL_PRIM int HL_NAME(relation_register)(bevy_world *world, vstring *name) {
    if (world == NULL || world->rust == NULL || name == NULL) return -1;
    return bevy_rs_relation_register(world->rust, hl_to_utf8(name->bytes));
}

HL_PRIM bool HL_NAME(relation_bind)(bevy_world *world, int kind, int bridge_id) {
    return world != NULL && world->rust != NULL && kind >= 0 && bridge_id >= 0
        && bevy_rs_relation_bind(world->rust, (uint32_t)kind, (uint32_t)bridge_id);
}

HL_PRIM bool HL_NAME(relation_set)(bevy_world *world, int kind, int child, int parent) {
    return world != NULL && world->rust != NULL && kind >= 0
        && bevy_rs_relation_set(world->rust, (uint32_t)kind, (uint32_t)child, (uint32_t)parent);
}

HL_PRIM bool HL_NAME(relation_remove)(bevy_world *world, int kind, int child) {
    return world != NULL && world->rust != NULL && kind >= 0
        && bevy_rs_relation_remove(world->rust, (uint32_t)kind, (uint32_t)child);
}

HL_PRIM int HL_NAME(relation_parent)(bevy_world *world, int kind, int child) {
    return world == NULL || world->rust == NULL || kind < 0 ? -1
        : (int)bevy_rs_relation_parent(world->rust, (uint32_t)kind, (uint32_t)child);
}

HL_PRIM int HL_NAME(relation_count)(bevy_world *world, int kind, int parent) {
    return world == NULL || world->rust == NULL || kind < 0 ? -1
        : bevy_rs_relation_count(world->rust, (uint32_t)kind, (uint32_t)parent);
}

HL_PRIM bool HL_NAME(relation_fill)(bevy_world *world, int kind, int parent, varray *out) {
    return world != NULL && world->rust != NULL && kind >= 0 && out != NULL
        && bevy_rs_relation_fill(world->rust, (uint32_t)kind, (uint32_t)parent,
            (uint32_t *)hl_aptr(out, int), (size_t)out->size);
}

HL_PRIM int HL_NAME(component_insert)(
    bevy_world *world,
    int entity,
    int component,
    vdynamic *value,
    bool reject_duplicate
) {
    bevy_hl_root *root;
    uint32_t result;
    if (world == NULL || world->rust == NULL || component < 0 || value == NULL) {
        return 0;
    }
    root = bevy_hl_root_create(value);
    if (root == NULL) {
        return 0;
    }
    result = bevy_rs_component_insert(
        world->rust,
        (uint32_t)entity,
        (uint32_t)component,
        root,
        0,
        reject_duplicate
    );
    if (result != 1) {
        bevy_hl_root_release(root);
    }
    return (int)result;
}

HL_PRIM int HL_NAME(component_insert_inline)(
    bevy_world *world, int entity, int component, vdynamic *value, bool reject_duplicate
) {
    union { uint64_t alignment; unsigned char bytes[128]; } scratch;
    size_t size, alignment;
    void *copy;
    uint32_t result;
    if (world == NULL || world->rust == NULL || component < 0 || value == NULL
        || !component_layout(value->t, &size, &alignment)) return 0;
    copy = size <= sizeof(scratch.bytes) ? scratch.bytes : malloc(size);
    if (copy == NULL) return 0;
    if (size != 0) {
        const void *payload = value->t->kind == HSTRUCT ? value->v.ptr : (const void *)&value->v;
        if (payload == NULL) {
            if (copy != scratch.bytes) free(copy);
            return 0;
        }
        memcpy(copy, payload, size);
    }
    result = bevy_rs_component_insert(world->rust, (uint32_t)entity, (uint32_t)component,
        copy, component_type_tag(value->t), reject_duplicate);
    if (copy != scratch.bytes) free(copy);
    return (int)result;
}

/* Copy before returning to Haxe. The Bevy address is valid only during this call. */
static vdynamic *read_component(component_value value) {
    hl_type *type;
    vdynamic *copy;
    if (value.data == NULL) return NULL;
    if (value.type_tag == 0) return ((bevy_hl_root *)value.data)->value;
    type = (hl_type *)value.type_tag;
    if (type->kind == HBOOL) return hl_alloc_dynbool(*(bool *)value.data);
    copy = hl_alloc_dynamic(type);
    if (type->kind == HSTRUCT) {
        copy->v.ptr = hl_alloc_obj(type);
        memcpy(copy->v.ptr, value.data, (size_t)type->obj->rt->size);
    } else {
        memcpy(&copy->v, value.data, (size_t)hl_type_size(type));
    }
    return copy;
}

HL_PRIM vdynamic *HL_NAME(component_get)(bevy_world *world, int entity, int component) {
    component_value value;
    if (world == NULL || world->rust == NULL || component < 0
        || !bevy_rs_component_get(world->rust, (uint32_t)entity, (uint32_t)component, &value)) {
        return NULL;
    }
    // Copying an inline value can trigger GC while its Bevy storage is borrowed.
    bevy_world *volatile keep_world = world;
    vdynamic *result = read_component(value);
    (void)keep_world;
    return result;
}

HL_PRIM bool HL_NAME(component_has)(bevy_world *world, int entity, int component) {
    return world != NULL && world->rust != NULL && component >= 0
        && bevy_rs_component_has(world->rust, (uint32_t)entity, (uint32_t)component);
}

HL_PRIM bool HL_NAME(component_remove)(bevy_world *world, int entity, int component) {
    return world != NULL && world->rust != NULL && component >= 0
        && bevy_rs_component_remove(world->rust, (uint32_t)entity, (uint32_t)component);
}

HL_PRIM bevy_query *HL_NAME(query_new)(bevy_world *world, varray *required, varray *excluded) {
    bevy_query *query;
    const uint32_t *required_data;
    const uint32_t *excluded_data;
    int required_len;
    int excluded_len;
    if (world == NULL || world->rust == NULL || required == NULL || excluded == NULL) {
        return NULL;
    }
    required_len = required->size;
    excluded_len = excluded->size;
    required_data = (const uint32_t *)hl_aptr(required, int);
    excluded_data = (const uint32_t *)hl_aptr(excluded, int);

    query = (bevy_query *)hl_gc_alloc_finalizer(sizeof(bevy_query));
    query->finalize = bevy_query_finalize;
    query->world = world;
    query->count = (size_t)required_len;
    query->values = query->count == 0 ? NULL : calloc(query->count, sizeof(component_value));
    query->rust = NULL;
    if (query->count != 0 && query->values == NULL) return NULL;
    query->rust = bevy_rs_query_new(
        world->rust,
        required_data,
        (size_t)required_len,
        excluded_data,
        (size_t)excluded_len
    );
    if (query->rust == NULL) {
        bevy_query_finalize(query);
        return NULL;
    }
    return query;
}

HL_PRIM void HL_NAME(query_close)(bevy_query *query) {
    bevy_query_finalize(query);
}

HL_PRIM bool HL_NAME(query_refresh)(bevy_world *world, bevy_query *query) {
    return world != NULL && world->rust != NULL
        && query != NULL && query->rust != NULL && query->world == world
        && bevy_rs_query_refresh(world->rust, query->rust);
}

HL_PRIM int HL_NAME(query_fill_values)(
    bevy_world *world,
    bevy_query *query,
    int index,
    varray *out
) {
    uint32_t entity;
    vdynamic **values;
    if (world == NULL || world->rust == NULL || query == NULL || query->rust == NULL
        || query->world != world || out == NULL || out->at->kind != HDYN
        || (size_t)out->size != query->count) {
        return -1;
    }
    entity = bevy_rs_query_fill_values(world->rust, query->rust, index, query->values, query->count);
    if (entity == UINT32_MAX) return -1;
    // Keep base addresses visible to HashLink's stack scanner during allocation.
    bevy_world *volatile keep_world = world;
    bevy_query *volatile keep_query = query;
    varray *volatile keep_out = out;
    values = hl_aptr(out, vdynamic *);
    for (size_t i = 0; i < query->count; ++i)
        values[i] = read_component(query->values[i]);
    (void)keep_world;
    (void)keep_query;
    (void)keep_out;
    return (int)entity;
}

HL_PRIM int HL_NAME(query_len)(bevy_query *query) {
    return query == NULL || query->rust == NULL ? 0 : bevy_rs_query_len(query->rust);
}

HL_PRIM int HL_NAME(query_entity_at)(bevy_query *query, int index) {
    return query == NULL || query->rust == NULL
        ? -1
        : (int)bevy_rs_query_entity_at(query->rust, index);
}

DEFINE_PRIM(_I32, bridge_version, _NO_ARG);
DEFINE_PRIM(_BEVY_WORLD, world_new, _NO_ARG);
DEFINE_PRIM(_VOID, world_close, _BEVY_WORLD);
DEFINE_PRIM(_VOID, world_clear_trackers, _BEVY_WORLD);
DEFINE_PRIM(_I32, component_register, _BEVY_WORLD _I32 _STRING _BOOL);
DEFINE_PRIM(_I32, component_register_inline, _BEVY_WORLD _I32 _STRING _BOOL _TYPE);
DEFINE_PRIM(_I32, spawn, _BEVY_WORLD);
DEFINE_PRIM(_BOOL, entity_exists, _BEVY_WORLD _I32);
DEFINE_PRIM(_I32, entity_generation, _BEVY_WORLD _I32);
DEFINE_PRIM(_BOOL, despawn, _BEVY_WORLD _I32);
DEFINE_PRIM(_I32, relation_register, _BEVY_WORLD _STRING);
DEFINE_PRIM(_BOOL, relation_bind, _BEVY_WORLD _I32 _I32);
DEFINE_PRIM(_BOOL, relation_set, _BEVY_WORLD _I32 _I32 _I32);
DEFINE_PRIM(_BOOL, relation_remove, _BEVY_WORLD _I32 _I32);
DEFINE_PRIM(_I32, relation_parent, _BEVY_WORLD _I32 _I32);
DEFINE_PRIM(_I32, relation_count, _BEVY_WORLD _I32 _I32);
DEFINE_PRIM(_BOOL, relation_fill, _BEVY_WORLD _I32 _I32 _ARR);
DEFINE_PRIM(_I32, component_insert, _BEVY_WORLD _I32 _I32 _DYN _BOOL);
DEFINE_PRIM(_I32, component_insert_inline, _BEVY_WORLD _I32 _I32 _DYN _BOOL);
DEFINE_PRIM(_DYN, component_get, _BEVY_WORLD _I32 _I32);
DEFINE_PRIM(_BOOL, component_has, _BEVY_WORLD _I32 _I32);
DEFINE_PRIM(_BOOL, component_remove, _BEVY_WORLD _I32 _I32);
DEFINE_PRIM(_BEVY_QUERY, query_new, _BEVY_WORLD _ARR _ARR);
DEFINE_PRIM(_VOID, query_close, _BEVY_QUERY);
DEFINE_PRIM(_BOOL, query_refresh, _BEVY_WORLD _BEVY_QUERY);
DEFINE_PRIM(_I32, query_fill_values, _BEVY_WORLD _BEVY_QUERY _I32 _ARR);
DEFINE_PRIM(_I32, query_len, _BEVY_QUERY);
DEFINE_PRIM(_I32, query_entity_at, _BEVY_QUERY _I32);
