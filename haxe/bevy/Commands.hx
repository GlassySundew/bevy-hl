package bevy;

#if macro
import haxe.macro.Expr;
import bevy.macro.WorldMacro;
#end

private typedef ComponentValue = {
	final id : Int;
	final value : Dynamic;
}

private enum WriteMode {
	Add;
	AddIfMissing;
	Replace;
}

private enum Command {
	Write( entity : Entity, components : Array<ComponentValue>, mode : WriteMode );
	Remove( entity : Entity, ids : Array<Int> );
	Spawn( components : Array<ComponentValue> );
	Despawn( entity : Entity );
}

private class CommandScope {

	public var buffer : Null<CommandBuffer>;

	public function new( buffer : CommandBuffer ) {

		this.buffer = buffer;
	}
}

/** A scoped view of FIFO ECS writes for a single update listener. */
abstract Commands( CommandScope ) {

	inline function new( buffer : CommandBuffer ) {

		this = new CommandScope( buffer );
	}

	public #if !macro macro #else static #end function add(
		ethis : ExprOf<Commands>, entity : ExprOf<Entity>, components : Array<Expr>
	) : ExprOf<Void> {

		return macro @:privateAccess $ethis.enqueueWrite( $entity, ${componentValues( components )}, Add );
	}

	public #if !macro macro #else static #end function addIfMissing(
		ethis : ExprOf<Commands>, entity : ExprOf<Entity>, components : Array<Expr>
	) : ExprOf<Void> {

		return macro @:privateAccess $ethis.enqueueWrite( $entity, ${componentValues( components )}, AddIfMissing );
	}

	public #if !macro macro #else static #end function replace(
		ethis : ExprOf<Commands>, entity : ExprOf<Entity>, components : Array<Expr>
	) : ExprOf<Void> {

		return macro @:privateAccess $ethis.enqueueWrite( $entity, ${componentValues( components )}, Replace );
	}

	public #if !macro macro #else static #end function remove(
		ethis : ExprOf<Commands>, entity : ExprOf<Entity>, componentTypes : Array<Expr>
	) : ExprOf<Void> {

		final ids = [for ( type in componentTypes )
			(@:privateAccess WorldMacro.componentFromTypeExpr( type )).id];
		return macro @:privateAccess $ethis.enqueueRemove( $entity, [$a{ids}] );
	}

	/** Spawns the entity when the buffer runs. */
	public #if !macro macro #else static #end function spawn(
		ethis : ExprOf<Commands>, components : Array<Expr>
	) : ExprOf<Void> {

		return macro @:privateAccess $ethis.enqueueSpawn( ${componentValues( components )} );
	}

	public function despawn( entity : Entity ) : Void {

		enqueue( Despawn( entity ) );
	}

	#if macro
	static function componentValues( components : Array<Expr> ) : Expr {

		final values = [for ( component in components ) {
			final id = (@:privateAccess WorldMacro.componentFromValue( component )).id;
			macro { id: $id, value: $component };
		}];
		return macro [$a{values}];
	}
	#end

	function enqueueWrite( entity : Entity, components : Array<ComponentValue>, mode : WriteMode ) : Void {

		enqueue( Write( entity, components, mode ) );
	}

	function enqueueRemove( entity : Entity, ids : Array<Int> ) : Void {

		enqueue( Remove( entity, ids ) );
	}

	function enqueueSpawn( components : Array<ComponentValue> ) : Void {

		enqueue( Spawn( components ) );
	}

	inline function enqueue( command : Command ) : Void {

		@:privateAccess requireBuffer().enqueue( command );
	}

	inline function requireBuffer() : CommandBuffer {

		final buffer = this.buffer;
		if ( buffer == null )
			throw "Bevy command buffer is closed";
		return buffer;
	}

	inline function close() : CommandBuffer {

		final buffer = requireBuffer();
		this.buffer = null;
		return buffer;
	}

	inline function discard() : Void {

		@:privateAccess close().discard();
	}

	inline function apply( world : World ) : Void {

		@:privateAccess close().apply( world );
	}
}

/** Reusable storage owned by a command-enabled system. */
@:noCompletion
class CommandBuffer {

	final pending : Array<Command> = [];
	var inUse = false;

	public function new() {}

	public function open() : Commands {

		// A nested invocation must not append to the active listener's batch.
		final buffer = inUse ? new CommandBuffer() : this;
		buffer.inUse = true;
		return @:privateAccess new Commands( buffer );
	}

	function enqueue( command : Command ) : Void {

		pending.push( command );
	}

	function discard() : Void {

		pending.resize( 0 );
		inUse = false;
	}

	function apply( world : World ) : Void {

		try {
			for ( command in pending )
				switch command {
					case Write( entity, components, mode ): write( world, entity, components, mode );
					case Remove( entity, ids ):
						for ( id in ids )
							world.removeDynamic( entity, id );
					case Spawn( components ): spawnWith( world, components );
					case Despawn( entity ): world.despawn( entity );
				}
		} catch ( error : Dynamic ) {
			discard();
			throw error;
		}
		discard();
	}

	static function write( world : World, entity : Entity, components : Array<ComponentValue>, mode : WriteMode ) : Void {

		for ( component in components )
			switch mode {
				case Add: world.insertDynamic( entity, component.id, component.value );
				case AddIfMissing:
					if ( !world.hasDynamic( entity, component.id ) )
						world.insertDynamic( entity, component.id, component.value );
				case Replace: world.replaceDynamic( entity, component.id, component.value );
			}
	}

	static function spawnWith( world : World, components : Array<ComponentValue> ) : Void {

		final entity = world.spawn();
		try {
			write( world, entity, components, Add );
		} catch ( error : Dynamic ) {
			world.despawn( entity );
			throw error;
		}
	}
}
