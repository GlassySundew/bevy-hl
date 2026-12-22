package bevy;

/** Stable entity reference containing the bridge handle and Bevy generation. */
@:struct
@:structInit
class EntityHandle {

	// The native bridge never issues handle 0.
	var rawEntity : Int;
	public var ent( get, set ) : Null<Entity>;
	public var gen : Int;

	public function new( ent : Null<Entity>, gen : Int ) {

		set_ent( ent );
		this.gen = gen;
	}

	inline function get_ent() : Null<Entity> {

		return rawEntity == 0 ? null : new Entity( rawEntity );
	}

	inline function set_ent( value : Null<Entity> ) : Null<Entity> {

		rawEntity = value == null ? 0 : value.handle;
		return value;
	}

	public inline function toString() : String {

		return 'ent : $ent, gen : $gen';
	}

	public inline function equals( handle : EntityHandle ) {

		return handle.rawEntity == rawEntity && handle.gen == gen;
	}

	public inline function clone() : EntityHandle {

		return new EntityHandle( ent, gen );
	}
}
