package bevy;

import bevy.Native.NativeWorld;
#if macro
import haxe.macro.Expr;
import bevy.macro.WorldMacro;
import bevy.macro.EventMacro;
import bevy.macro.ResourceMacro;
#end

class World {

	public final activeSystems : SystemList;
	public final systemSortMode : SystemSortMode;
	public final resources : ResourceStore;
	public final updateErrors : Array<SystemExecutionError> = [];

	@:noCompletion
	public final eventBus : EventBus;

	public var hasUpdateErrors( get, never ) : Bool;
	public var activeEntities( get, never ) : Array<Entity>;
	public var lastUpdate : Float = haxe.Timer.stamp();

	@:noCompletion
	public var nativeHandle( default, null ) : NativeWorld;

	final registeredComponentStorages : Array<Null<DynamicComponentStorage>> = [];
	final relationshipKinds : Map<String, Int> = [];

	var closed : Bool = false;

	public function new( ?systemSortMode : SystemSortMode = Priority ) {

		this.systemSortMode = systemSortMode;
		nativeHandle = Native.world_new();
		if ( nativeHandle == null )
			throw "Could not create Bevy world";
		synchronizeComponentCatalog();
		eventBus = new EventBus();
		resources = new ResourceStore();
		activeSystems = new SystemList( this, "ActiveSystems" );
		activeSystems.activateLifecycle();
	}

	inline function get_hasUpdateErrors() : Bool return updateErrors.length > 0;
	inline function get_activeEntities() : Array<Entity> return entities();

	public function update( ?dt : Float ) : Void {

		ensureOpen();
		final now = haxe.Timer.stamp();
		final elapsed = dt == null ? now - lastUpdate : dt;
		lastUpdate = now;
		updateErrors.resize( 0 );
		var updateError : Null<haxe.Exception> = null;
		try activeSystems.runScheduledUpdate( Math.max( 0, elapsed ) )
		catch( error : haxe.Exception ) updateError = error;
		try eventBus.advanceTick() catch( error : haxe.Exception ) {
			Native.world_clear_trackers( nativeHandle );
			throw error;
		}
		Native.world_clear_trackers( nativeHandle );
		if ( updateError != null ) throw updateError;
	}

	@:allow( bevy.SystemList )
	function reportSystemError(
		systemList : SystemList,
		system : System,
		error : haxe.Exception,
		deltaTime : Float,
		step : Float
	) : Void {

		updateErrors.push( {
			systemName : Std.string( system ),
			systemListName : systemList.name,
			error : error,
			deltaTime : deltaTime,
			step : step
		} );
	}

	public #if !macro macro #else static #end function send<T>(
		ethis : ExprOf<World>,
		event : ExprOf<T>,
		?tickOffset : ExprOf<Int>
	) : ExprOf<T> {

		return EventMacro.send( ethis, event, tickOffset );
	}

	public #if !macro macro #else static #end function insertResource<T>(
		ethis : ExprOf<World>, resourceType : ExprOf<Class<T>>, value : ExprOf<T>
	) : ExprOf<T> {

		return ResourceMacro.insert( ethis, resourceType, value );
	}

	/** Returns a resource, throwing a descriptive error when it is absent. */
	public #if !macro macro #else static #end function resource<T>(
		ethis : ExprOf<World>, resourceType : ExprOf<Class<T>>
	) : ExprOf<T> {

		return ResourceMacro.get( ethis, resourceType, true );
	}

	public #if !macro macro #else static #end function tryResource<T>(
		ethis : ExprOf<World>, resourceType : ExprOf<Class<T>>
	) : ExprOf<Null<T>> {

		return ResourceMacro.get( ethis, resourceType, false );
	}

	public #if !macro macro #else static #end function hasResource<T>(
		ethis : ExprOf<World>, resourceType : ExprOf<Class<T>>
	) : ExprOf<Bool> {

		return ResourceMacro.has( ethis, resourceType );
	}

	public #if !macro macro #else static #end function removeResource<T>(
		ethis : ExprOf<World>, resourceType : ExprOf<Class<T>>
	) : ExprOf<Null<T>> {

		return ResourceMacro.remove( ethis, resourceType );
	}

	/** Echoes-compatible resource aliases. */
	public #if !macro macro #else static #end function setService<T>(
		ethis : ExprOf<World>, resourceType : ExprOf<Class<T>>, value : ExprOf<T>
	) : ExprOf<T> {

		return ResourceMacro.insert( ethis, resourceType, value );
	}

	public #if !macro macro #else static #end function getService<T>(
		ethis : ExprOf<World>, resourceType : ExprOf<Class<T>>
	) : ExprOf<T> {

		return ResourceMacro.get( ethis, resourceType, true );
	}

	public function close() : Void {

		if ( !closed ) {

			#if (bevy_inline_components && !macro)
			Native.world_assert_writable( nativeHandle );
			#end
			var lifecycleError : Null<haxe.Exception> = null;
			try activeSystems.removeAll( SystemStopReason.WorldClosing )
			catch( error : haxe.Exception )
				lifecycleError = error;
			try activeSystems.deactivateLifecycle( SystemStopReason.WorldClosing )
			catch( error : haxe.Exception ) {
				if ( lifecycleError == null ) lifecycleError = error;
			}
			eventBus.clear();
			resources.clear();
			Native.world_close( nativeHandle );
			closed = true;
			if ( lifecycleError != null ) throw lifecycleError;
		}
	}

	public inline function spawn() : Entity {

		ensureOpen();
		return new Entity( Native.spawn( nativeHandle ) );
	}

	public inline function entityExists( entity : Entity ) : Bool {

		return !closed && Native.entity_exists( nativeHandle, entity.handle );
	}

	/** Validates both liveness and the captured native Bevy generation. */
	public inline function isHandleValid(
		handle : Null<EntityHandle>
	) : Bool {

		return handle != null && handle.ent != null
			&& Native.entity_generation( nativeHandle, handle.ent.handle ) == handle.gen;
	}

	/** Validates both liveness and the captured native Bevy generation. */
	public inline function isEntityValid(
		entity : Null<Entity>,
		gen : Null<Int>
	) : Bool {

		return entity != null && gen != null
			&& Native.entity_generation( nativeHandle, entity.handle ) == gen;
	}

	public inline function getGen( entity : Entity ) : Int {

		ensureOpen();
		return Native.entity_generation( nativeHandle, entity.handle );
	}

	public inline function makeHandle( entity : Entity ) : EntityHandle {

		return { ent : entity, gen : getGen( entity ) };
	}

	public inline function despawn( entity : Entity ) : Bool {

		ensureOpen();
		return Native.despawn( nativeHandle, entity.handle );
	}

	/** Despawns a fresh snapshot of query matches and returns the number removed. */
	public function despawnQuery( query : QueryBase ) : Int {

		ensureOpen();
		if ( query.world != this )
			throw "Cannot despawn entities using a query from another world";
		var removed = 0;
		for ( entity in query.entities ) {
			if ( despawn( entity ) ) removed++;
		}
		return removed;
	}

	function relationshipKind( name : String ) : Int {
		ensureOpen();
		final cached = relationshipKinds.get( name );
		if ( cached != null ) return cached;
		final kind = Native.relation_register( nativeHandle, name );
		if ( kind < 0 ) throw 'Could not register relationship $name';
		relationshipKinds.set( name, kind );
		return kind;
	}

	@:noCompletion public function parentDynamic( child : Entity, name : String ) : Null<Entity> {
		final handle =
			Native.relation_parent( nativeHandle, relationshipKind( name ), child.handle );
		return handle < 0 ? null : new Entity( handle );
	}

	@:noCompletion public function relatedCountDynamic( parent : Entity, name : String ) : Int {
		#if macro
		return 0;
		#else
		final count = Native.relation_count( nativeHandle, relationshipKind( name ), parent.handle );
		if ( count < 0 ) throw 'Invalid parent $parent for relationship $name';
		return count;
		#end
	}

	/** Returns a fresh snapshot. The native relationship target remains private. */
	@:noCompletion public function relatedDynamic(
		parent : Entity,
		name : String
	) : Array<Entity> {

		#if macro
		return [];
		#else
		final count = relatedCountDynamic( parent, name );
		final handles = new hl.NativeArray<Int>( count );
		if ( !Native.relation_fill( nativeHandle, relationshipKind( name ), parent.handle, handles ) )
			throw 'Could not read relationship $name for $parent';
		return [for ( index in 0...count ) new Entity( handles[index] )];
		#end
	}

	public #if !macro macro #else static #end function parentOf(
		ethis : ExprOf<World>,
		child : ExprOf<Entity>,
		kind : Expr
	) : ExprOf<Null<Entity>> {

		return WorldMacro.parentOf( ethis, child, kind );
	}

	public #if !macro macro #else static #end function related(
		ethis : ExprOf<World>,
		parent : ExprOf<Entity>,
		kind : Expr
	) : ExprOf<Array<Entity>> {

		return WorldMacro.related( ethis, parent, kind );
	}

	public #if !macro macro #else static #end function relatedCount(
		ethis : ExprOf<World>,
		parent : ExprOf<Entity>,
		kind : Expr
	) : ExprOf<Int> {

		return WorldMacro.relatedCount( ethis, parent, kind );
	}

	/** Returns a fresh snapshot of every currently live entity in this world. */
	public function entities() : Array<Entity> {

		#if macro
		return [];
		#else
		ensureOpen();
		final emptyRequired = new hl.NativeArray<Int>( 0 );
		final emptyExcluded = new hl.NativeArray<Int>( 0 );
		final query = Native.query_new( nativeHandle, emptyRequired, emptyExcluded );
		if ( query == null )
			throw "Could not create Bevy entity inspection query";
		final result = new Array<Entity>();
		final length = Native.query_len( query );
		for ( index in 0...length )
			result.push( new Entity( Native.query_entity_at( query, index ) ) );
		Native.query_close( query );
		return result;
		#end
	}

	/** Returns registered component views currently present on an entity. */
	public function componentsOf( entity : Entity ) : Array<DynamicComponentStorage> {

		ensureOpen();
		synchronizeComponentCatalog();
		if ( !entityExists( entity ) ) return [];
		final result = new Array<DynamicComponentStorage>();
		for ( storage in registeredComponentStorages )
			if ( storage != null && storage.exists( entity ) ) result.push( storage );
		return result;
	}

	@:noCompletion public inline function insertDynamic(
		entity : Entity,
		component : Int,
		value : Dynamic
	) : Void {

		ensureOpen();
		final definition = ComponentCatalog.get( component );
		if ( definition != null && definition.relationship ) {

			insertRelationshipComponent(
				entity,
				component,
				value,
				definition.name,
				#if( debug || ecs_duplicate_add_check ) true #else false #end
			);
			return;
		}
		final result = insertComponentValue(
			entity, component, value, definition,
			#if( debug || ecs_duplicate_add_check ) true #else false #end
		);
		if ( result == Native.COMPONENT_INSERT_DUPLICATE ) {
			final storage = component >= 0 && component < registeredComponentStorages.length
				? registeredComponentStorages[component]
				: null;
			final componentName = storage == null ? Std.string( component ) : storage.componentType;
			throw 'Cannot add duplicate component $componentName to $entity';
		}
		if ( result != Native.COMPONENT_INSERTED )
			throw 'Could not insert component $component into $entity';
	}

	/** Replaces a component without applying the duplicate-add guard. */
	@:noCompletion public inline function replaceDynamic(
		entity : Entity,
		component : Int,
		value : Dynamic
	) : Void {

		ensureOpen();
		final definition = ComponentCatalog.get( component );
		if ( definition != null && definition.relationship ) {
			insertRelationshipComponent( entity, component, value, definition.name, false );
			return;
		}
		if ( insertComponentValue( entity, component, value, definition, false ) != Native.COMPONENT_INSERTED )
			throw 'Could not replace component $component on $entity';
	}

	inline function insertComponentValue( entity : Entity, component : Int, value : Dynamic,
		definition : Null<ComponentCatalog.ComponentDefinition>, rejectDuplicate : Bool ) : Int {

		#if (bevy_inline_components && !macro)
		if ( definition != null && definition.layout != "" )
			return Native.component_insert_inline( nativeHandle, entity.handle, component, value, rejectDuplicate );
		#end
		return Native.component_insert( nativeHandle, entity.handle, component, value, rejectDuplicate );
	}

	@:noCompletion public inline function getDynamic(
		entity : Entity,
		component : Int
	) : Dynamic {

		ensureOpen();
		return Native.component_get( nativeHandle, entity.handle, component );
	}

	@:noCompletion public inline function hasDynamic(
		entity : Entity,
		component : Int
	) : Bool {

		ensureOpen();
		return Native.component_has( nativeHandle, entity.handle, component );
	}

	@:noCompletion public inline function removeDynamic( entity : Entity, component : Int ) : Bool {

		ensureOpen();
		final removed = Native.component_remove( nativeHandle, entity.handle, component );
		final definition = ComponentCatalog.get( component );
		if ( removed && definition != null && definition.relationship )
			Native.relation_remove( nativeHandle, relationshipKind( definition.name ), entity.handle );
		return removed;
	}

	function insertRelationshipComponent( entity : Entity, component : Int, value : Dynamic,
		name : String, rejectDuplicate : Bool ) : Void {
		ensureComponentRegistered( component );
		if ( rejectDuplicate && Native.component_has( nativeHandle, entity.handle, component ) )
			throw 'Cannot add duplicate component $name to $entity';
		final target : Dynamic = value == null ? null : Reflect.field( value, "target" );
		if ( target == null || !Std.isOfType( target, Int ) )
			throw 'Relationship $name requires a target entity';
		final kind = relationshipKind( name );
		if ( !Native.relation_bind( nativeHandle, kind, component ) )
			throw 'Could not bind relationship $name to component $component';
		final oldParent = Native.relation_parent( nativeHandle, kind, entity.handle );
		if ( !Native.relation_set( nativeHandle, kind, entity.handle, ( cast target : Entity ).handle ) )
			throw 'Cannot link $entity to $target through $name';
		final result =
			Native.component_insert( nativeHandle, entity.handle, component, value, false );
		if ( result != Native.COMPONENT_INSERTED ) {
			if ( oldParent < 0 )
				Native.relation_remove( nativeHandle, kind, entity.handle );
			else
				Native.relation_set( nativeHandle, kind, entity.handle, oldParent );
			throw 'Could not insert relationship component $name into $entity';
		}
	}

	/** Registers every component descriptor generated for this binary. */
	@:noCompletion public function synchronizeComponentCatalog() : Void {

		ensureOpen();
		for ( id => definition in ComponentCatalog.all() )
			if ( definition != null && registeredComponentId( id ) < 0 )
				registerComponent( id, definition.name, definition.sparse, definition.relationship ? "" : definition.layout );
	}

	/** Registers a macro-assigned component ID once in this native world. */
	@:noCompletion public function registerComponent(
		compileId : Int,
		name : String,
		sparse : Bool,
		?layout : String = ""
	) : Int {

		ensureOpen();
		if ( compileId < 0 ) throw 'Invalid component id $compileId for $name';
		final existing = compileId < registeredComponentStorages.length
			? registeredComponentStorages[compileId]
			: null;
		if ( existing != null ) {
			if ( existing.componentType != name || existing.sparse != sparse )
				throw 'Component id $compileId is already registered as ${existing.componentType}';
			return existing.storageId;
		}
		final registered =
			#if (bevy_inline_components && !macro)
			layout != ""
				? Native.component_register_inline( nativeHandle, compileId, name, sparse, componentLayoutType( layout ) )
				:
			#end
			Native.component_register( nativeHandle, compileId, name, sparse );
		if ( registered != compileId )
			throw 'Could not register component $name at bridge id $compileId';
		final storage = new DynamicComponentStorage( this, registered, name, sparse );
		while ( registeredComponentStorages.length <= compileId )
			registeredComponentStorages.push( null );
		registeredComponentStorages[compileId] = storage;
		return registered;
	}

	#if (bevy_inline_components && !macro)
	static function componentLayoutType( layout : String ) : hl.Type {

		return switch layout {
			case "Int": hl.Type.get( (0 : Int) );
			case "Float": hl.Type.get( (0.0 : Float) );
			case "Bool": hl.Type.get( false );
			case "Single": hl.Type.get( (0.0 : Single) );
			case "hl.UI8": hl.Type.get( (0 : hl.UI8) );
			case "hl.UI16": hl.Type.get( (0 : hl.UI16) );
			case "hl.I64": hl.Type.get( (0 : hl.I64) );
			default:
				final cls : hl.BaseType.Class = cast Type.resolveClass( layout );
				if ( cls == null ) throw 'Could not resolve inline Bevy component type $layout';
				cls.__type__;
		}
	}
	#end

	/** Returns a cached native ID, or -1 when this world has not registered it. */
	@:noCompletion public function registeredComponentId( compileId : Int ) : Int {

		final storage = compileId >= 0 && compileId < registeredComponentStorages.length
			? registeredComponentStorages[compileId]
			: null;
		return storage == null ? -1 : storage.storageId;
	}

	/** Validates a macro-assigned ID before native component access. */
	@:noCompletion public function ensureComponentRegistered( component : Int ) : Void {

		ensureOpen();
		if ( component < 0 ) throw 'Invalid component id $component';
		if ( registeredComponentId( component ) < 0 ) {
			final definition = ComponentCatalog.get( component );
			if ( definition != null )
				registerComponent( component, definition.name, definition.sparse, definition.relationship ? "" : definition.layout );
		}
		if ( registeredComponentId( component ) < 0 )
			throw 'Component id $component is not registered in this world';
	}

	public #if !macro macro #else static #end function add<T>(
		ethis : ExprOf<World>,
		entity : ExprOf<Entity>,
		component : ExprOf<T>
	) : ExprOf<T> {

		return WorldMacro.add( ethis, entity, component );
	}

	/**
	 * Explicitly replaces an entity's component value. This bypasses the
	 * duplicate-add guard and retains Bevy's insert-if-absent behavior.
	 */
	public #if !macro macro #else static #end function replace<T>(
		ethis : ExprOf<World>,
		entity : ExprOf<Entity>,
		component : ExprOf<T>
	) : ExprOf<T> {

		return WorldMacro.replace( ethis, entity, component );
	}

	public #if !macro macro #else static #end function get<T>(
		ethis : ExprOf<World>,
		entity : ExprOf<Entity>,
		componentType : ExprOf<Class<T>>
	) : ExprOf<Null<T>> {

		return WorldMacro.get( ethis, entity, componentType );
	}

	public #if !macro macro #else static #end function has<T>(
		ethis : ExprOf<World>,
		entity : ExprOf<Entity>,
		componentType : ExprOf<Class<T>>
	) : ExprOf<Bool> {

		return WorldMacro.has( ethis, entity, componentType );
	}

	public #if !macro macro #else static #end function remove<T>(
		ethis : ExprOf<World>,
		entity : ExprOf<Entity>,
		componentType : ExprOf<Class<T>>
	) : ExprOf<Bool> {

		return WorldMacro.remove( ethis, entity, componentType );
	}

	/**
	 * Iterates a snapshot matching every required type and none of the excluded
	 * types. Component values follow the entity argument in required-list order.
	 *
	 *     world.each([Position, Velocity], (entity, position, velocity) -> ...);
	 *     world.each([Position], callback, [Sleeping]);
	 */
	public #if !macro macro #else static #end function each(
		ethis : ExprOf<World>,
		required : Expr,
		callback : Expr,
		?excluded : Expr
	) : ExprOf<Void> {

		return WorldMacro.each( ethis, required, callback, excluded );
	}

	/** Creates a reusable specification backed by fresh Bevy snapshots. */
	public #if !macro macro #else static #end function getQuery(
		ethis : ExprOf<World>,
		required : Expr,
		?excluded : Expr
	) : ExprOf<QueryBase> {

		return WorldMacro.query( ethis, required, excluded );
	}

	/** Short alias for getQuery(). */
	public #if !macro macro #else static #end function query(
		ethis : ExprOf<World>,
		required : Expr,
		?excluded : Expr
	) : ExprOf<QueryBase> {

		return WorldMacro.query( ethis, required, excluded );
	}

	inline function ensureOpen() : Void {

		if ( closed )
			throw "Bevy world is closed";
	}
}

typedef SystemExecutionError = {
	var systemName : String;
	var systemListName : String;
	var error : haxe.Exception;
	var deltaTime : Float;
	var step : Float;
};
