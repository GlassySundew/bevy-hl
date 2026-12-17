package bevy;

/** Ordered, nestable group of systems driven by its own clock. */
@:bevySkipSystemBuild
class SystemList extends System {

	public static function atRate(
		world : World,
		ticksPerSecond : Float,
		?name : String = "SystemList",
		?priority : Int = 0
	) : SystemList {

		final clock = new Clock();
		clock.setRate( ticksPerSecond );
		return new SystemList( world, name, clock, priority );
	}

	public final clock : Clock;
	public var name : String;
	public var length( get, never ) : Int;

	final systems : Array<System> = [];
	var updateOrder : Null<Array<System>>;

	public function new(
		world : World,
		?name : String = "SystemList",
		?clock : Clock,
		?priority : Int = 0
	) {

		super( world, priority );

		this.name = name;
		this.clock = clock == null ? new Clock() : clock;
	}

	inline function get_length() : Int {

		return systems.length;
	}

	override function startChildren() : Void {

		for ( system in systems.copy() ) {

			if ( system.parent == this )
				system.activateLifecycle();
		}
	}

	override function stopChildren(
		reason : SystemStopReason,
		activationFailed : Bool
	) : Null<haxe.Exception> {

		final childReason : SystemStopReason =
			reason == WorldClosing
				? WorldClosing
				: ParentStopped;
		final children = systems.copy();
		if ( activationFailed )
			children.reverse();
		var firstError : Null<haxe.Exception> = null;
		for ( system in children ) {

			if ( system.parent != this )
				continue;
			try {

				system.deactivateLifecycle( childReason );
			} catch( error : haxe.Exception ) {

				if ( firstError == null )
					firstError = error;
			}
		}
		return firstError;
	}

	override function isTransitioning() : Bool {

		return
			super.isTransitioning()
			|| Lambda.exists(
				systems,
				system -> system.isTransitioning()
			);
	}

	override function __update__( dt : Float ) : Void {

		super.__update__( dt );

		if ( !enabled || lifecycleState != Active )
			return;
		clock.addTime( dt );
		while (
			enabled
			&& lifecycleState == Active
			&& clock.hasNext()
		) {

			final order = getUpdateOrder();
			final step = clock.next();
			for ( system in order ) {

				if ( !enabled || lifecycleState != Active )
					return;
				if ( system.parent != this )
					continue;
				try {

					system.runScheduledUpdate( step );
				} catch( error : haxe.Exception ) {

					world.reportSystemError( this, system, error, dt, step );
				}
			}
		}
	}

	/** Attaches a child, moving it from its previous parent if needed. */
	public function add( system : System ) : SystemList {

		if ( system.parent == this )
			return this;
		checkAttachment( system );
		if ( system.parent != null ) {

			system.parent.remove( system, SystemStopReason.Reparented );
			if ( system.parent != null )
				throw 'Cannot attach $system while it is being removed';
			checkAttachment( system );
		}

		insert( system );
		system.parent = this;
		invalidateUpdateOrder();
		if ( lifecycleState == Active || lifecycleState == Activating ) {

			try {

				system.activateLifecycle();
			} catch( error : haxe.Exception ) {

				systems.remove( system );
				system.parent = null;
				invalidateUpdateOrder();
				throw error;
			}
		}
		return this;
	}

	function checkAttachment( system : System ) : Void {

		if ( system.world != world )
			throw 'Cannot attach $system to a SystemList from another world';
		if ( system == this )
			throw "A SystemList cannot contain itself";
		if ( system == world.activeSystems )
			throw "The world's root SystemList cannot have a parent";
		if ( Std.isOfType( system, SystemList ) && ( cast system : SystemList ).exists( this ) )
			throw "SystemList nesting cannot contain a cycle";

		checkTransition( system );
	}

	function checkTransition( system : System ) : Void {

		if ( system.isTransitioning() )
			throw 'Cannot change the parent of $system during a lifecycle transition';
	}

	function insert( system : System ) : Void {

		final index =
			world.systemSortMode == Priority
				? Lambda.findIndex( systems, existing -> existing.priority < system.priority )
				: -1;
		if ( index < 0 )
			systems.push( system );
		else
			systems.insert( index, system );
	}

	@:allow( bevy.System )
	function recalculateOrder( system : System ) : Void {

		if ( world.systemSortMode != Priority )
			return;
		if ( systems.remove( system ) ) {

			insert( system );
			invalidateUpdateOrder();
		}
	}

	@:allow( bevy.System )
	function invalidateUpdateOrder() : Void {

		updateOrder = null;
	}

	function getUpdateOrder() : Array<System> {

		if ( updateOrder == null )
			updateOrder =
				world.systemSortMode == Relative
					? sortRelativeOrder()
					: systems.copy();

		return updateOrder;
	}

	function sortRelativeOrder() : Array<System> {

		final classes : Map<String, Array<Int>> = [];
		final names = systems.map( system -> Type.getClassName( Type.getClass( system ) ) );
		for ( index => className in names ) {
			var instances = classes.get( className );
			if ( instances == null ) {
				instances = [];
				classes.set( className, instances );
			}
			instances.push( index );
		}

		final outgoing : Array<Array<Int>> = [for ( _ in systems ) []];
		final incoming = [for ( _ in systems ) 0];
		for ( index => system in systems ) {

			for ( order in system.getUpdateConstraints() ) {

				final target = switch order {

					case Before( type ) | After( type ):
						type;
				};
				final instances = classes.get( Type.getClassName( target ) );
				if ( instances == null )
					continue;

				final before = order.match( Before( _ ) );
				for ( other in instances ) {

					final source = before ? index : other;
					final destination = before ? other : index;
					outgoing[source].push( destination );
					incoming[destination]++;
				}
			}
		}

		final result = [];
		for ( _ in systems ) {

			// Break ties between runnable systems by attachment order.
			final next = incoming.indexOf( 0 );
			if ( next < 0 ) {

				final blocked = [
					for ( index => count in incoming )
						if ( count > 0 ) names[index]
				];
				throw
					'Relative system order cycle in'
					+ ' "$name". Blocked systems: ${blocked.join( ", " )}';
			}
			incoming[next] = -1;
			result.push( systems[next] );
			for ( dependent in outgoing[next] ) incoming[dependent]--;
		}
		return result;
	}

	/** Detaches a direct child and ends its current activation. */
	public function remove( system : System, ?reason : SystemStopReason = Removed ) : SystemList {

		if ( system.parent == this ) {

			checkTransition( system );
			if ( !systems.remove( system ) )
				return this;
			invalidateUpdateOrder();

			var failure : Null<haxe.Exception> = null;
			try {

				system.deactivateLifecycle( reason );
			} catch( error : haxe.Exception )
				failure = error;
			system.parent = null;
			if ( failure != null ) throw failure;
		}
		return this;
	}

	public function removeAll( ?reason : SystemStopReason = Removed ) : SystemList {

		var firstError : Null<haxe.Exception> = null;
		while ( systems.length > 0 ) {
			final system = systems[systems.length - 1];
			try {

				remove( system, reason );
			} catch( error : haxe.Exception ) {

				if ( system.parent == this )
					throw error;
				if ( firstError == null )
					firstError = error;
			}
		}
		if ( firstError != null ) throw firstError;
		return this;
	}

	public function exists( system : System ) : Bool {

		var current = system.parent;
		while ( current != null && current != this )
			current = current.parent;
		return current == this;
	}

	public function find<T : System>( type : Class<T> ) : Null<T> {

		for ( system in systems ) {
			if ( Std.isOfType( system, type ) )
				return cast system;
			if ( Std.isOfType( system, SystemList ) ) {
				final found = ( cast system : SystemList ).find( type );
				if ( found != null )
					return found;
			}
		}
		return null;
	}

	public inline function iterator() : Iterator<System> {

		return systems.iterator();
	}

	public inline function keyValueIterator() : KeyValueIterator<Int, System> {

		return systems.keyValueIterator();
	}

	override public function toString() : String {

		return '$name: $systems';
	}
}
