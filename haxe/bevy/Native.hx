package bevy;

#if macro
typedef NativeWorld = Dynamic;

typedef NativeQuery = Dynamic;

typedef NativeInts = Dynamic;
typedef NativeValues = Dynamic;
#else
typedef NativeWorld = hl.Abstract<"bevy_world">;

typedef NativeQuery = hl.Abstract<"bevy_query">;

typedef NativeInts = hl.NativeArray<Int>;
typedef NativeValues = hl.NativeArray<Dynamic>;
#end

@:hlNative( "bevy" )
class Native {

	public static inline final COMPONENT_INSERT_FAILED = 0;
	public static inline final COMPONENT_INSERTED = 1;
	public static inline final COMPONENT_INSERT_DUPLICATE = 2;

	public static function bridge_version() : Int {

		return 0;
	}

	public static function world_new() : NativeWorld {

		return null;
	}

	#if (bevy_inline_components && !macro)
	@:allow(bevy.World)
	static function world_assert_writable( world : NativeWorld ) : Void {}

	@:allow(bevy.QueryBase)
	static function query_begin_read( world : NativeWorld, query : NativeQuery ) : Bool return false;

	@:allow(bevy.ReadOnlyQuery)
	@:allow(bevy.QueryBase)
	static function query_end_read( query : NativeQuery ) : Void {}

	@:allow(bevy.ReadOnlyQuery)
	static function query_borrow_column( query : NativeQuery, component : Int,
		out : hl.NativeArray<hl.Bytes> ) : Bool return false;

	@:allow(bevy.ReadOnlyQuery)
	static function query_borrow_field( query : NativeQuery, component : Int,
		path : String, offset : hl.Ref<Int> ) : Int return -1;
	#end

	public static function world_close( world : NativeWorld ) : Void {}

	public static function world_clear_trackers( world : NativeWorld ) : Void {}

	public static function component_register(
		world : NativeWorld,
		bridgeId : Int,
		name : String,
		sparse : Bool
	) : Int {

		return -1;
	}

	#if (bevy_inline_components && !macro)
	public static function component_register_inline(
		world : NativeWorld, bridgeId : Int, name : String, sparse : Bool, type : hl.Type
	) : Int return -1;

	public static function component_insert_inline(
		world : NativeWorld, entity : Int, component : Int, value : Dynamic, rejectDuplicate : Bool
	) : Int return 0;
	#end

	public static function component_insert(
		world : NativeWorld,
		entity : Int,
		component : Int,
		value : Dynamic,
		rejectDuplicate : Bool
	) : Int {

		return 0;
	}

	public static function component_get(
		world : NativeWorld,
		entity : Int,
		component : Int
	) : Dynamic {

		return null;
	}

	public static function component_has(
		world : NativeWorld,
		entity : Int,
		component : Int
	) : Bool {

		return false;
	}

	public static function component_remove(
		world : NativeWorld,
		entity : Int,
		component : Int
	) : Bool {

		return false;
	}

	public static function spawn(
		world : NativeWorld
	) : Int {

		return -1;
	}

	public static function entity_exists(
		world : NativeWorld,
		entity : Int
	) : Bool {

		return false;
	}

	public static function entity_generation(
		world : NativeWorld,
		entity : Int
	) : Int {

		return -1;
	}

	public static function despawn(
		world : NativeWorld,
		entity : Int
	) : Bool {

		return false;
	}

	public static function relation_register(world : NativeWorld, name : String) : Int return -1;
	public static function relation_bind(world : NativeWorld, kind : Int, bridgeId : Int) : Bool return false;
	public static function relation_set(world : NativeWorld, kind : Int, child : Int, parent : Int) : Bool return false;
	public static function relation_remove(world : NativeWorld, kind : Int, child : Int) : Bool return false;
	public static function relation_parent(world : NativeWorld, kind : Int, child : Int) : Int return -1;
	public static function relation_count(world : NativeWorld, kind : Int, parent : Int) : Int return -1;
	public static function relation_fill(world : NativeWorld, kind : Int, parent : Int, out : NativeInts) : Bool return false;

	public static function query_new(
		world : NativeWorld,
		required : NativeInts,
		excluded : NativeInts
	) : NativeQuery {

		return null;
	}

	public static function query_close(
		query : NativeQuery
	) : Void {}

	public static function query_refresh(
		world : NativeWorld,
		query : NativeQuery
	) : Bool {

		return false;
	}

	public static function query_fill_values(
		world : NativeWorld,
		query : NativeQuery,
		index : Int,
		out : NativeValues
	) : Int {

		return -1;
	}

	public static function query_len(
		query : NativeQuery
	) : Int {

		return 0;
	}

	public static function query_entity_at(
		query : NativeQuery,
		index : Int
	) : Int {

		return -1;
	}
}
