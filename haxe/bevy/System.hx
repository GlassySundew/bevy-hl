package bevy;

#if macro
import haxe.macro.Expr;
import bevy.macro.WorldMacro;
import bevy.macro.EventMacro;
#end

#if !macro
@:autoBuild( bevy.macro.SystemBuilder.build() )
#end
class System {

	public final world : World;
	public final lifetime : SystemLifetime;
	public final deferredQueue : Array<Void -> Void> = [];

	public var lifecycleState( default, null ) : SystemLifecycleState = Inactive;
	public var parent( default, null ) : Null<SystemList>;

	/** This system's local update setting. Disabled ancestors also suspend its updates. */
	public var enabled( default, null ) : Bool = true;
	public var priority( default, set ) : Int;
	public var dt( default, null ) : Float = 0;
	public var resourceTypes( get, never ) : Array<String>;

	@:noCompletion
	final __eventSubscriptions : Array<IEventSubscription> = [];
	@:noCompletion
	final __lifecycleSubscriptions : Array<SystemLifecycleSubscription> = [];

	var instanceOrder : Null<Array<SystemOrder>>;
	var eventHandlersConfigured : Bool = false;

	public function new( world : World, ?priority : Int ) {

		this.world = world;
		lifetime = new SystemLifetime();
		this.priority = priority == null ? __getDefaultPriority__() : priority;
	}

	function set_priority( value : Int ) : Int {

		priority = value;
		if ( parent != null )
			parent.recalculateOrder( this );

		return value;
	}

	inline function get_resourceTypes() : Array<String> return __resourceTypeNames__();

	@:allow( bevy.SystemList )
	@:allow( bevy.World )
	final function activateLifecycle() : Void {

		if ( lifecycleState != Inactive )
			return;
		lifecycleState = Activating;
		try {

			startChildren();
			lifetime.begin();
			__injectResources__();
			__initializeQueries__();

			if ( !eventHandlersConfigured ) {

				eventHandlersConfigured = true;
				__registerEventHandlers__();
			}
			for ( subscription in __eventSubscriptions )
				subscription.activate();
			onActivate();
		} catch( exception : haxe.Exception ) {

			finalizeDeactivation( ActivationFailed( exception ) );
			throw exception;
		}
		lifecycleState = Active;
		dispatchLifecycle( Started );
	}

	@:allow( bevy.SystemList )
	@:allow( bevy.World )
	final function deactivateLifecycle( ?reason : SystemStopReason = Removed ) : Void {

		if ( lifecycleState != Active )
			return;
		final failure = finalizeDeactivation( reason );
		if ( failure != null )
			throw failure;
	}

	function finalizeDeactivation( reason : SystemStopReason ) : Null<haxe.Exception> {

		final activationFailed = lifecycleState == Activating;
		lifecycleState = Deactivating;
		var firstError = stopChildren( reason, activationFailed );
		if ( !lifetime.open ) {

			lifecycleState = Inactive;
			return firstError;
		}
		for ( subscription in __eventSubscriptions )
			subscription.deactivate();
		try {

			onStop( reason );
		} catch( error : haxe.Exception ) {

			if ( firstError == null )
				firstError = error;
		}
		if ( !activationFailed ) {

			try {

				onDeactivate();
			} catch( error : haxe.Exception ) {

				if ( firstError == null )
					firstError = error;
			}
		}
		final cleanupError = lifetime.close();
		if ( firstError == null ) firstError = cleanupError;
		lifecycleState = Inactive;
		final observerError = dispatchLifecycle( Stopped( reason ) );
		if ( firstError == null ) firstError = observerError;
		return firstError;
	}

	function startChildren() : Void {}

	function stopChildren(
		reason : SystemStopReason,
		activationFailed : Bool
	) : Null<haxe.Exception> {

		return null;
	}

	function isTransitioning() : Bool {

		return lifecycleState == Activating || lifecycleState == Deactivating;
	}

	@:allow( bevy.SystemList )
	@:allow( bevy.World )
	inline function runScheduledUpdate( dt : Float ) : Void {

		if ( enabled && lifecycleState == Active )
			__update__( dt );
	}

	function __update__( dt : Float ) : Void {

		this.dt = dt;
		for ( subscription in __eventSubscriptions )
			subscription.drain();
	}

	function __registerEventHandlers__() : Void {}

	function __injectResources__() : Void {}

	function __initializeQueries__() : Void {}

	function __resourceTypeNames__() : Array<String> {

		return [];
	}

	function flushDeferred() : Void {

		while ( deferredQueue.length > 0 ) {
			final callback = deferredQueue.shift();
			if ( callback != null ) callback();
		}
	}

	@:noCompletion
	function addEventSubscription( subscription : IEventSubscription ) : Void {

		__eventSubscriptions.push( subscription );
	}

	function __getDefaultPriority__() : Int {

		return 0;
	}

	/** In relative mode, run this instance before siblings of the given class. */
	public function updateBefore( type : Class<System> ) : System {
		return addUpdateOrder( type, Before( type ) );
	}

	/** In relative mode, run this instance after siblings of the given class. */
	public function updateAfter( type : Class<System> ) : System {
		return addUpdateOrder( type, After( type ) );
	}

	function addUpdateOrder( type : Class<System>, order : SystemOrder ) : System {
		if ( type == null ) throw "Update order requires a system class";
		if ( instanceOrder == null ) instanceOrder = [];
		instanceOrder.push( order );
		if ( parent != null )
			parent.invalidateUpdateOrder();
		return this;
	}

	function __defaultUpdateOrder__() : Array<SystemOrder> return [];

	@:allow( bevy.SystemList )
	function getUpdateConstraints() : Array<SystemOrder> {

		final defaults = __defaultUpdateOrder__();
		return instanceOrder == null ? defaults : defaults.concat( instanceOrder );
	}

	public dynamic function onActivate() : Void {}

	/** Reason-aware deactivation hook. Prefer this over the legacy onDeactivate(). */
	public dynamic function onStop( reason : SystemStopReason ) : Void {}

	/** Legacy zero-argument hook retained for migration. */
	public dynamic function onDeactivate() : Void {}

	/** Observes lifecycle transitions. The returned subscription must be retained to unsubscribe. */
	public function observeLifecycle( callback : SystemLifecycleEvent -> Void ) : SystemLifecycleSubscription {

		final subscription = new SystemLifecycleSubscription( this, callback );
		__lifecycleSubscriptions.push( subscription );
		return subscription;
	}

	@:allow( bevy.SystemLifecycleSubscription )
	function removeLifecycleSubscription( subscription : SystemLifecycleSubscription ) : Void {

		__lifecycleSubscriptions.remove( subscription );
	}

	function dispatchLifecycle( event : SystemLifecycleEvent ) : Null<haxe.Exception> {

		var firstError : Null<haxe.Exception> = null;
		for ( subscription in __lifecycleSubscriptions.copy() ) {
			if ( !subscription.subscribed ) continue;
			try subscription.callback( event ) catch( error : haxe.Exception ) {
				if ( firstError == null ) firstError = error;
			}
		}
		return firstError;
	}

	/** Convenience helpers kept close to Echoes system code for migration. */
	function createEntity() : Entity {

		return world.spawn();
	}

	function destroyEntity( entity : Entity ) : Entity {

		world.despawn( entity );
		return entity;
	}

	/** Echoes migration helper delegated to this system's world. */
	function isHandleValid(
		handle : Null<EntityHandle>
	) : Bool {

		return world.isHandleValid( handle );
	}

	function getGen( entity : Entity ) : Int return world.getGen( entity );

	function makeHandle( entity : Entity ) : EntityHandle return world.makeHandle( entity );

	private #if !macro macro #else static #end function addComponent(
		ethis : ExprOf<System>,
		entity : ExprOf<Entity>,
		components : Array<Expr>
	) : ExprOf<Entity> {

		final target = macro __bevyEntity;
		final operations = [for ( component in components )
			WorldMacro.add( macro $ethis.world, target, component )];
		return macro {
			final __bevyEntity : bevy.Entity = $entity;
			$b{operations};
			__bevyEntity;
		};
	}

	/** Adds component values only when their types are not already present. */
	private #if !macro macro #else static #end function addComponentIfMissing(
		ethis : ExprOf<System>,
		entity : ExprOf<Entity>,
		components : Array<Expr>
	) : ExprOf<Entity> {

		final target = macro __bevyEntity;
		final operations = [for ( component in components )
			WorldMacro.addIfMissing( macro $ethis.world, target, component )];
		return macro {
			final __bevyEntity : bevy.Entity = $entity;
			$b{operations};
			__bevyEntity;
		};
	}

	private #if !macro macro #else static #end function getComponent<T>(
		ethis : ExprOf<System>,
		entity : ExprOf<Entity>,
		componentType : ExprOf<Class<T>>
	) : ExprOf<Null<T>> {

		return WorldMacro.get( macro $ethis.world, entity, componentType );
	}

	/** Explicitly replaces component values, bypassing the duplicate-add guard. */
	private #if !macro macro #else static #end function replaceComponent(
		ethis : ExprOf<System>,
		entity : ExprOf<Entity>,
		components : Array<Expr>
	) : ExprOf<Entity> {

		final target = macro __bevyEntity;
		final operations = [for ( component in components )
			WorldMacro.replace( macro $ethis.world, target, component )];
		return macro {
			final __bevyEntity : bevy.Entity = $entity;
			$b{operations};
			__bevyEntity;
		};
	}

	private #if !macro macro #else static #end function hasComponent<T>(
		ethis : ExprOf<System>,
		entity : ExprOf<Entity>,
		componentType : ExprOf<Class<T>>
	) : ExprOf<Bool> {

		return WorldMacro.has( macro $ethis.world, entity, componentType );
	}

	private #if !macro macro #else static #end function removeComponent(
		ethis : ExprOf<System>,
		entity : ExprOf<Entity>,
		componentTypes : Array<Expr>
	) : ExprOf<Entity> {

		final target = macro __bevyEntity;
		final operations = [for ( componentType in componentTypes )
			WorldMacro.remove( macro $ethis.world, target, componentType )];
		return macro {
			final __bevyEntity : bevy.Entity = $entity;
			$b{operations};
			__bevyEntity;
		};
	}

	private #if !macro macro #else static #end function emitEvent<T>(
		ethis : ExprOf<System>,
		event : ExprOf<T>,
		?tickOffset : ExprOf<Int>
	) : ExprOf<T> {

		return EventMacro.send( macro $ethis.world, event, tickOffset );
	}

	/** Attaches to a list and starts the system if the list is active or starting. */
	public inline function attachTo( parent : SystemList ) : Void {

		parent.add( this );
	}

	/** Removes this system from its parent and ends its current activation. */
	public function detach() : Void {

		if ( parent != null )
			parent.remove( this );
	}

	/** Allows updates when this system and its ancestors are running. */
	public inline function enable() : Void {

		enabled = true;
	}

	/** Suspends future updates while preserving attachment and the current activation. */
	public inline function disable() : Void {

		enabled = false;
	}

	public function toString() : String {

		return Type.getClassName( Type.getClass( this ) );
	}
}
