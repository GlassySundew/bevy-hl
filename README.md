# Bevy ECS bridge for HashLink

This library embeds `bevy_ecs` 0.19 in a HashLink `.hdll`. It is intentionally
single-threaded for now and has an isolated Haxe sample

## Layout

- `rust/src/lib.rs` owns Bevy worlds, dynamic component registration, entities,
  and query snapshots.
- `bevy_hl.c` is the HashLink ABI shim. It roots Haxe component objects while
  Bevy owns them and releases the roots when Bevy drops or replaces them.
- `haxe/bevy` is the haxelib API and macro layer.
- `sample` exercises the current bridge without depending on the game.

The call path is:

```text
Haxe macro-generated code -> HashLink native primitive -> C ABI shim -> Bevy ECS
```

Haxe macros run in the compiler process; they do not call Bevy directly. They
resolve component types and storage metadata. Generated code refers to a
static field keyed by the component type name. At startup, the catalog assigns
dense bridge IDs from the named descriptors, and each field resolves its ID
once. Module-bound descriptors survive when `--connect` reuses a typed
module, so a newly typed module and a cached module can use the same type
regardless of typing order. Event IDs use the same strategy.

When a world starts, it registers every discovered descriptor with Bevy once.
Because Bevy owns its internal `ComponentId` allocation, Rust retains a compact
per-world vector from bridge ID to Bevy ID.

## Current API

```haxe
final world = new bevy.World();
final entity = world.spawn();

world.add(entity, new Position(1, 2));
world.add(entity, new Velocity(0.5, -1));

world.each([Position, Velocity], (entity, position, velocity) -> {
    position.x += velocity.x;
}, [Sleeping]);

final position = world.get(entity, Position);
world.has(entity, Velocity);
world.remove(entity, Velocity);
entity.despawn(world);
world.close();
```

Build with `-D bevy_inline_components` to store eligible component payloads in
Bevy. Rebuild the native bridge for this flag. Eligible types are HashLink
scalars (including distinct Haxe typedefs of the same scalar) and `@:struct`
classes with pointer-free instance fields. Nested struct fields need
`@:packed` for inline layout. The native bridge validates the actual HashLink
type and layout at registration and checks the type again on writes.

`world.get`, dynamic storage reads, and query parameters return detached copies
for inline components. Commit a modified copy with `world.replace(entity,
value)`, or `storage.replace(entity, value)` for dynamic storage. Inserting or
replacing copies the value into Bevy, so later changes to the input object have
no effect. Existing game code can adopt this flag after migrating code that
mutates component objects or relies on their identity.

Use `query.withReadOnly` to borrow fields directly from inline Bevy storage.
Bind a required component by type with `rows.read(ComponentType)` before
the row loop. The returned function takes a row index and exposes typed
read-only properties. Packed nested fields use normal property access,
and scalar components expose `.value` with the original component type.

```haxe
final query = world.query([UnitChunk]);
final total = query.withReadOnly(rows -> {
    final chunkAt = rows.read(UnitChunk);
    var total = 0;
    for (row in 0...rows.length)
        total += chunkAt(row).x;
    return total;
});
```

Readers support integer, 64-bit integer, float, and boolean fields. Invalid
paths, type mismatches, and managed columns throw. The scope GC-roots the
native world and query and releases both if the callback returns or throws.
Readers retained past the callback throw on use. Structural changes and
component writes on that world throw for the duration of the borrow, including
spawn, despawn, relationship changes, and closing the world. Other worlds
remain independent. The scope follows the bridge's owning-thread restriction.

A system update can mix borrowed and copied components. Mark a required
inline component parameter with `@:read_only`. The macro matches the declared
component type and generates typed read-only properties for its public stored
fields. Access them directly, including packed nested fields such as
`component.inner.x`. A scalar component exposes `component.value` with its
declared component type, including abstracts backed by a scalar.
Read-only views also expose public getter properties such as
`EntityHandle.ent`. Borrowed views invoke computed getters on a detached
component copy when accessed. Stored fields still read directly from inline
storage, and the view exposes no setters.
Public instance methods of pointer-free structs are also available. For
example, a read-only `EntityHandle` supports `equals` and `clone`. Each method
runs on a fresh detached receiver in both storage modes. Mutations to that
receiver are discarded unless you explicitly write an owned result to ECS.
Unmarked parameters keep normal access semantics, including copy-on-read for
inline components and optional filters.

```haxe
@:upd
function move(@:read_only velocity : Velocity, position : Position, entity : bevy.Entity,
    commands : bevy.Commands) {
    position.x += velocity.x;
    commands.replace(entity, position);
}
```

Declare a required `bevy.Commands` parameter on an update listener to queue
ECS writes. Commands from all matching entities run in FIFO order after that
listener's traversal releases the query and before the next listener starts.
An update listener without a query applies its commands when it returns.
The same timing applies with and without inline storage. Borrowed parameters
expire at the end of the traversal, so extract any needed field values before
queueing commands.

Commands support `add`, `addIfMissing`, `replace`, `remove`, `spawn`, and
`despawn`. They use the world's component rules, including explicit typedef
annotations for scalar aliases. Arguments are evaluated when queued. Mutable
objects retain their identity until the command runs. `spawn` creates the
entity at apply time and returns no entity handle.

If a listener throws, its buffer is discarded. If applying a command throws,
the remaining commands are discarded and earlier successful writes stand.
The system reuses its queue across listeners and ticks. Each injected
`Commands` value expires when its listener ends, including values captured
by callbacks for later use.
The existing `deferredQueue` still runs arbitrary callbacks at the end of
the system update.

`-D bevy_component_report=components.tsv` writes a sorted list of registered
components and their unmanaged classification at compile time. The bare flag
writes to stdout. It works independently of the inline storage flag.

Components use Bevy table storage by default. Mark a component class with
`@:bevySparseSet` to use sparse-set storage.

Primitive values and primitive-backed typedefs/abstracts can also be components,
for example `typedef Dirty = Bool` or `typedef Flags = Int`. Use an explicit
type annotation when inserting one so the macro records the alias rather than
the underlying primitive: `world.add(entity, (flags : UnitReplIngestFlags))`.

Debuggers and tooling can inspect the dynamic world without relying on internal
Bevy storage layouts. `world.entities()` returns a fresh live-entity snapshot,
and `world.componentsOf(entity)` returns `DynamicComponentStorage` views for
the components currently attached to that entity. These views expose canonical
and short type names and support the same get/add/remove operations as queries.

Queries currently materialize a snapshot of matching entity handles. Required
component values are passed to the callback in the same order as the type list;
the optional third list excludes components. Component objects remain ordinary
Haxe objects, so mutations made by Haxe are visible on later reads.

Reusable runtime query specifications are available for services and generic
systems such as `RelationBuild`:

```haxe
final query:bevy.QueryBase = world.getQuery(
    [ParentLink, ChildrenSlice],
    [Disabled]
);

final snapshot = query.entities;
for (entity in snapshot) {
    final parent:ParentLink = query.componentStorages[0].get(entity);
    final children:ChildrenSlice = query.componentStorages[1].get(entity);
}

query.iterUntyped((entity, components) -> {
    final parent:ParentLink = components[0];
});
```

The macro records component names, sparse/table metadata, and the IDs returned
for that world. `componentStorages` preserves required-list order and supports
`get`, `exists`, `add`, and `remove`; `excludeComponentStorage` describes the
negative filters.

The query object owns a persistent native Bevy `QueryState`. Every `entities`,
`length`, or iteration request refreshes that state into a reusable entity
buffer, so structural changes remain visible without rebuilding the query or
allocating a native cursor. Capture `final snapshot = query.entities` when
consistency across multiple passes matters. Snapshots are safe to iterate while
component operations structurally change the world.

Pass a query to `world.despawnQuery` to remove all entities that match when the
call starts. The query must belong to that world. The call returns the number
of entities removed, or zero for an inactive query or an empty result.

```haxe
final destroyQuery = world.getQuery([Position], [Sleeping]);
final removed = world.despawnQuery(destroyQuery);
```

## Build and run

Requirements for Windows:

- HashLink source/build
- Haxe on `PATH`
- CMake and Visual Studio 2019 C++ tools
- Rust 1.95.0 (selected by `rust-toolchain.toml`)

Place this project into your hashlink/libs/

Run:
```bat
build.bat
sample\run.bat
```

For a Windows build with native debug symbols, run `build.bat debug`. This builds
both the C shim and Rust core in Debug mode and writes `bevy.hdll` and its
matching `bevy.pdb` to `build-win\bin\Debug`. Use that exact DLL in the server
process. Add `build-win\bin\Debug` to WPA's symbol search path for the matching
PDB. `build.bat` without an argument still builds Release into
`build-win\bin\Release`.

On Linux, build HashLink's shared library first, then build the bridge:

```sh
make -C ../.. libhl.so
export LD_LIBRARY_PATH="$PWD/../..${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
bash build.sh
```

The Linux output is `build-linux/bin/bevy.hdll`. Linux requires CMake 3.20+,
a C compiler, Cargo, and Rust 1.95.0. CMake searches `LD_LIBRARY_PATH` for
`libhl.so`; an installed HashLink library works too.

The sample runner builds `bevy.hdll`, compiles `sample.hxml`, copies the native
library beside the bytecode for execution, and removes that copy afterwards.
It will use your HashLink executable; the bridge itself is built
in Release mode.

For library usage in haxe project:

```bat
haxelib dev bevy-hl {your\path\to\hashlink}\libs\bevy
```

(Don't forget to add bevy.hdll to your PATH(windows) or LD_LIBRARY_PATH(linux))

## Current constraints

- All world access and component destruction must happen on the owning
  HashLink thread.
- Haxe objects are opaque dynamically registered Bevy components. Native Rust
  systems cannot yet borrow their fields as typed Rust structs.
- Queries are immediate snapshots rather than cached Bevy `QueryState` values.
- Native Bevy schedules/messages, observers, and
  change detection are not exposed yet. The Haxe-facing system scheduler and
  typed event router are single-threaded and described below.

The next useful layers are native Bevy observers and change tracking. They can
reuse the same macro technique: compile-time Haxe types become stable runtime
registrations.

## Relationships

Mark an immutable source component with `@:bevyRelationship`. Its final `target`
field holds a `bevy.Entity`. Each marked type defines an independent one-to-many
relationship:

```haxe
@:bevyRelationship
class ItemSlotParent {
    public final target:bevy.Entity;
    public function new(target:bevy.Entity) this.target = target;
}

world.add(slot, new ItemSlotParent(inventory));
world.replace(slot, new ItemSlotParent(otherInventory)); // reparent immediately
world.remove(slot, ItemSlotParent);                        // unlink immediately

final parent = world.get(slot, ItemSlotParent)?.target;
final slots:Array<bevy.Entity> = world.related(inventory, ItemSlotParent);
final slotCount:Int = world.relatedCount(inventory, ItemSlotParent);
```

The source remains a regular queryable Haxe component. Bevy stores a separate
native source component and reverse target collection for each relationship
type. The bridge keeps both sides synchronized during add, replace, remove, and
despawn. `related` returns a fresh snapshot; changing it cannot change the
relationship. Parent despawn detaches children but does not despawn them.
`relatedCount` reads the native reverse collection size without creating a list.
Invalid or self targets are rejected. Change a link by replacing its component;
do not mutate the component object through reflection or unsafe code.

## Resources

Resources are Haxe objects stored once per type and per `World`. The explicit
declared type is the key, so interfaces can be used independently of their
concrete implementation:

```haxe
world.insertResource(IOverworldContext, new LocationOverworldContext(location));
final context = world.resource(IOverworldContext);       // required
final optional = world.tryResource(IOverworldContext);   // nullable
world.hasResource(IOverworldContext);
world.removeResource(IOverworldContext);
```

`setService` and `getService` are compatibility aliases for existing Echoes
code. Resource references are released by `world.close()`; their own disposal
remains the application's responsibility.

Systems can request resources on instance fields. They are fetched whenever
the system activates, before `onActivate()`, and an absent required resource
prevents activation with a descriptive error:

```haxe
class PathSystem extends bevy.System {
    @:resource var context:IOverworldContext;
    @:resource var paths:Pathfinder;
}
```

`system.resourceTypes` exposes the macro-collected canonical type names for
future scheduling and access validation.

## Systems and clocks

Extend `bevy.System` and mark entity listeners with `@:update` (or any
unambiguous Echoes-style prefix such as `@:u` or `@:upd`). The build macro reads
the method signature and creates one persistent Bevy query per listener during
system activation. Steady-state updates reuse the query and its component IDs:

```haxe
@:priority(10)
class MovementSystem extends bevy.System {
    @:update
    @:exclude(Sleeping)
    function move(position:Position, velocity:Velocity, entity:bevy.Entity, dt:Float) {
        position.x += velocity.x * dt;
    }
}

final movement = new MovementSystem(world);
world.activeSystems.add(movement); // or movement.attachTo(world.activeSystems)
world.update(frameDeltaSeconds);
movement.disable();
world.update(frameDeltaSeconds);   // skips movement
movement.enable();
movement.detach();                // or world.activeSystems.remove(movement)
```

Attaching a system to an active list starts its lifecycle. A child of a detached
list starts when the list is attached. Moving a system to another list ends its
current activation and starts a new one if the destination list is active.
`parent` identifies the containing list, and `lifecycleState` reports its lifecycle.

Systems start with `enabled == true`. Disabling a system skips its scheduled
updates and event delivery while keeping its activation and resources alive.
Events still expire at the end of their world tick. Disabling a list suspends
its entire subtree and freezes its clock. Reenabling the list preserves
each child's own enabled setting and the list's accumulated time.

Listener parameters are interpreted as follows:

- `bevy.Entity` receives the matching entity.
- `Float` receives the current system-list tick length.
- Required component arguments form the query.
- Optional component arguments are fetched without becoming query requirements.
- `@:exclude(ComponentA, ComponentB)` adds negative query filters.
- In the default `Priority` mode, class-level `@:priority(expression)` or a
  constructor priority controls ordering within a list. Higher priorities run
  first and equal priorities retain insertion order.

Systems may be grouped into nested `SystemList` values. Each list owns a clock.

```haxe
final anchorUpdates = new bevy.SystemList(world, "LocationAnchorUpdates");
anchorUpdates.clock.setFixedTickLength(10); // once per ten seconds
anchorUpdates.add(new LocationAnchorLifecycleUpdate(world));
world.activeSystems.add(anchorUpdates);
```

For rate-based configuration, `SystemList.atRate(world, 3, "Regen")` creates a
three-ticks-per-second list, and `clock.setRate(3)` changes an existing clock.
Clocks retain fractional leftover time, can tick multiple times to catch up,
and expose `timeScale`, `maxTime`, and `maxTickLength` controls.

### Relative update order

Create a world with `new bevy.World(bevy.SystemSortMode.Relative)` to use relative
ordering in all of its lists. Class-level metadata and per-instance calls can be
combined. Each metadata entry takes one system class and can be repeated.

```haxe
@:updateAfter(InputSystem)
@:updateBefore(RenderSystem)
class MovementSystem extends bevy.System {
    // Update listeners
}

final world = new bevy.World(bevy.SystemSortMode.Relative);
world.activeSystems
    .add(new RenderSystem(world))
    .add(new MovementSystem(world))
    .add(relationBuild.updateBefore(MovementSystem))
    .add(new InputSystem(world));
```

Each constraint applies to all instances of the exact target class in the same
list. A target in another list has no effect. A missing target has no effect
until it is attached to that list. Among systems ready to run, the list picks
the earliest attached. Numeric priorities have no effect in relative mode.

`updateBefore` and `updateAfter` add constraints to one instance, including
instances with custom constructors. Attachments, removals, and new constraints
are reflected when that list starts its next update step. A cycle is reported
before that list updates any child in the step. Root cycles throw from
`world.update()`. Cycles in nested lists appear in `world.updateErrors`.
Relative ordering applies to update steps. Lifecycle and list iteration use
attachment order.

## Typed events

Events are declared where they are consumed: on system methods. `@:event`,
`@:onEvent`, `@:message`, and `@:bevy_event` are accepted spellings.

```haxe
class DamageEvent {
    public final amount:Int;

    public function new(amount) {
        this.amount = amount;
    }
}

class DamageSystem extends bevy.System {
    @:event
    function onDamage(event:DamageEvent, dt:Float):Void {
        trace('damage: ${event.amount}');
    }
}
```

Each matched entity and its required component values are transferred through
one bulk ABI call into a reusable row buffer. Optional components are fetched
separately because they do not participate in the required query layout.

Publish from ordinary code through the world, or from another system with the
`emitEvent` helper:

```haxe
world.send(new DamageEvent(entity, 5));       // current tick (offset 0)
world.send(new DamageEvent(entity, 5), 1);    // next tick
emitEvent(new DamageEvent(entity, 5), 2);     // two ticks later, inside a System
```

The event macro assigns every discovered event type an integer ID. Module-bound
resources restore this mapping when the Haxe compilation server reuses typed
modules, so incremental compilation does not depend on macro process state or
typing order. Runtime IDs may therefore be sparse. Each generated handler and
emitter carries its typed channel factory, allowing a world to create a missing
`EventChannel<T>` on first use. Emission still uses direct array indexing, and
channel payload arrays and listener callbacks remain typed rather than
`Dynamic`.

Delivery has deterministic tick semantics:

- Offset `0` is readable during the current world tick. An earlier system can
  therefore emit to a later system in the same ordered `SystemList` update.
- Offset `1` is readable on the next `world.update()`, offset `2` two updates
  later, and so on. Negative offsets are rejected.
- An event exists for exactly its selected delivery tick and is discarded when
  that world update ends. A paused or throttled listener which does not run in
  that tick intentionally misses it.
- Every active handler keeps an independent cursor over the shared typed array,
  so multiple systems see the same events and repeated clock steps do not
  consume the same event twice.
- A same-tick event cannot travel backward through system order: if its consumer
  already ran, use a positive offset or move the producer earlier.

The same payload object is delivered to every handler, so event payloads should
be treated as immutable. A listener accepts one typed event argument and may
also accept one or more `Float` arguments for its current clock tick length.
Primitive `Float` payloads are reserved for delta time; event classes, enums,
or other distinct Haxe types should be used instead.

An event payload may reserve a field named `entityHandle` of type
`bevy.EntityHandle`.
Additional handler arguments are then treated like a single-entity query:

```haxe
class ViewLoadedEvent {
    public final entityHandle:bevy.EntityHandle;
    public function new(entityHandle) this.entityHandle = entityHandle;
}

class ViewSystem extends bevy.System {
    @:event
    @:exclude(Sleeping)
    function onViewLoaded(
        event:ViewLoadedEvent,
        position:Position,
        inventory:Inventory,
        entity:bevy.Entity
    ):Void {}
}
```

Component IDs are resolved once when the system activates. For each event, the
generated typed callback reads `event.entityHandle`, verifies that it is still live,
checks every required and excluded component, fetches the requested values, and
only then invokes the method. `Entity` and `Float` arguments inject the selected
entity and the system's current delta time. Optional component arguments do not
filter delivery and receive `null` when absent. Events emitted with offset `0`
perform a liveness check. Events emitted with a positive tick offset additionally
compare the handle's captured generation at the start of dispatch, before any
component checks or fetches.

## System error isolation

Each `SystemList` catches exceptions around each child update, records the
failure on the world, and continues with later systems:

```haxe
world.update(dt); // dt is optional; wall-clock elapsed time is used if omitted

if (world.hasUpdateErrors) {
    for (failure in world.updateErrors) {
        trace('`${failure.systemName}` failed in `${failure.systemListName}`');
        trace('${failure.error}\n${failure.error.stack}');
        trace('frame dt=${failure.deltaTime}, list step=${failure.step}');
    }
}
```

`updateErrors` is cleared at the beginning of every `world.update()`. Errors in
nested or fixed-rate lists report the immediate list name and both the delta
received by that list and the actual clock step supplied to the system.

## System lifetimes

Every activation creates a fresh cleanup scope. Use it for subscriptions and
objects owned by that activation; cleanup runs in reverse registration order:

```haxe
override function onActivate() {
    projectionSub = lifetime.own(
        cameraProps.projType.subscribe(updateProjection),
        subscription -> subscription.unsubscribe()
    );
    lifetime.defer(() -> cameraController?.remove());
}

override function onStop(reason:bevy.SystemStopReason) {
    trace('system stopped because of $reason');
}
```

Stop reasons distinguish `Removed`, `ParentStopped`, `WorldClosing`,
`Reparented`, and `ActivationFailed(error)`. Cleanup still completes if a hook
or another cleanup fails, and activation failure rolls back list attachment.
The zero-argument `onDeactivate()` remains as a migration hook.

External owners can use `observeLifecycle(callback)`, which returns a removable
`SystemLifecycleSubscription`. Lifecycle observation is intentionally separate
from system-owned cleanup so callbacks do not accumulate across activations.
