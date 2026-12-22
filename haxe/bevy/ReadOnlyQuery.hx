package bevy;

#if bevy_inline_components
#if !macro
import bevy.Native.NativeQuery;
import hl.Type.TypeKind;
#end
import haxe.macro.Expr;

/** A scoped read-only view of a query snapshot. Readers yield scalar values. */
class ReadOnlyQuery {

	/** Binds a required inline component by its declared type. */
	public #if !macro macro #else static #end function read( scope : Expr, component : Expr ) : Expr {

		return bevy.macro.WorldMacro.readOnlyComponent( scope, component );
	}

	#if !macro
	public final length : Int;
	final nativeQuery : NativeQuery;
	final requiredIds : Array<Int>;
	final columns : Map<Int, hl.NativeArray<hl.Bytes>> = [];
	var world : Null<World>;
	var active : Bool = true;

	@:allow(bevy.QueryBase)
	function new( world : World, nativeQuery : NativeQuery, length : Int, requiredIds : Array<Int> ) {

		this.world = world;
		this.nativeQuery = nativeQuery;
		this.length = length;
		this.requiredIds = requiredIds;
	}

	@:allow(bevy.QueryBase)
	function finish() : Void {

		active = false;
		world = null;
		columns.clear();
		Native.query_end_read( nativeQuery );
	}

	public function entityAt( row : Int ) : Entity {

		checkRow( row );
		return new Entity( Native.query_entity_at( nativeQuery, row ) );
	}

	function componentById( id : Int, name : String, ?getters : ( Dynamic, String ) -> Dynamic ) : Int -> ReadOnlyComponent {

		checkActive();
		final index = requiredIds.indexOf( id );
		if ( index < 0 ) throw 'Read-only component $name is missing from the query';
		return component( index, getters );
	}

	/** Binds an inline query column to a factory for row-specific read-only views. */
	public function component( index : Int, ?getters : ( Dynamic, String ) -> Dynamic ) : Int -> ReadOnlyComponent {

		checkActive();
		final column = new ReadOnlyComponent.ReadOnlyComponentColumn( this, index, getters );
		return row -> {
			checkRow( row );
			return @:privateAccess new ReadOnlyComponent( column, row );
		};
	}

	function snapshotValue( component : Int, row : Int ) : Dynamic {

		final entity = entityAt( row );
		return world.getDynamic( entity, requiredIds[component] );
	}

	/** An empty path reads a scalar component. Use dots for packed nested fields. */
	public function intField( component : Int, path : String = "" ) : Int -> Int {

		var offset = 0;
		return switch fieldKind( component, path, offset ) {
			case HUI8: final column = columnAt( component ); row -> at( column, row ).getUI8( offset );
			case HUI16: final column = columnAt( component ); row -> at( column, row ).getUI16( offset );
			case HI32: final column = columnAt( component ); row -> at( column, row ).getI32( offset );
			default: throw 'Expected an Int field at component $component, path "$path"';
		}
	}

	public function floatField( component : Int, path : String = "" ) : Int -> Float {

		var offset = 0;
		return switch fieldKind( component, path, offset ) {
			case HF32: final column = columnAt( component ); row -> at( column, row ).getF32( offset );
			case HF64: final column = columnAt( component ); row -> at( column, row ).getF64( offset );
			default: throw 'Expected a Float field at component $component, path "$path"';
		}
	}

	public function boolField( component : Int, path : String = "" ) : Int -> Bool {

		var offset = 0;
		if ( fieldKind( component, path, offset ) != HBool )
			throw 'Expected a Bool field at component $component, path "$path"';
		final column = columnAt( component );
		return row -> at( column, row ).getUI8( offset ) != 0;
	}

	public function int64Field( component : Int, path : String = "" ) : Int -> hl.I64 {

		var offset = 0;
		if ( fieldKind( component, path, offset ) != HI64 )
			throw 'Expected a 64-bit Int field at component $component, path "$path"';
		final column = columnAt( component );
		return row -> {
			final bytes = at( column, row );
			return untyped $bgeti64( bytes, offset );
		};
	}

	function fieldKind( component : Int, path : String, offset : hl.Ref<Int> ) : TypeKind {

		checkActive();
		return cast Native.query_borrow_field( nativeQuery, component, path, offset );
	}

	function columnAt( component : Int ) : hl.NativeArray<hl.Bytes> {

		final cached = columns.get( component );
		if ( cached != null ) return cached;
		final column = new hl.NativeArray<hl.Bytes>( length );
		if ( !Native.query_borrow_column( nativeQuery, component, column ) )
			throw 'Could not borrow inline query component $component';
		columns.set( component, column );
		return column;
	}

	inline function at( column : hl.NativeArray<hl.Bytes>, row : Int ) : hl.Bytes {

		checkRow( row );
		return column[row];
	}

	inline function checkRow( row : Int ) : Void {

		checkActive();
		if ( row < 0 || row >= length ) throw 'Read-only query row $row is out of bounds';
	}

	inline function checkActive() : Void {

		if ( !active ) throw "Read-only query scope has ended";
	}
	#end
}
#end
