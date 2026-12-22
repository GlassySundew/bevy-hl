package bevy;

#if (bevy_inline_components && !macro)
/** Read-only component parameter generated for a system update listener. */
class ReadOnlyComponent {

	final column : ReadOnlyComponentColumn;
	final row : Int;

	function new( column : ReadOnlyComponentColumn, row : Int ) {

		this.column = column;
		this.row = row;
	}

	public inline function int( path : String = "" ) : Int return column.readInt( row, path );
	public inline function float( path : String = "" ) : Float return column.readFloat( row, path );
	public inline function bool( path : String = "" ) : Bool return column.readBool( row, path );
	public inline function int64( path : String = "" ) : hl.I64 return column.readInt64( row, path );

	@:noCompletion
	public inline function computed( path : String ) : Dynamic return column.readComputed( row, path );
}

@:noCompletion
class ReadOnlyComponentColumn {

	final ints : Map<String, Int -> Int> = [];
	final floats : Map<String, Int -> Float> = [];
	final bools : Map<String, Int -> Bool> = [];
	final int64s : Map<String, Int -> hl.I64> = [];
	final query : ReadOnlyQuery;
	final index : Int;
	final getters : Null<( Dynamic, String ) -> Dynamic>;

	public function new( query : ReadOnlyQuery, index : Int, getters : Null<( Dynamic, String ) -> Dynamic> ) {

		this.query = query;
		this.index = index;
		this.getters = getters;
		@:privateAccess query.columnAt( index );
	}

	public function readComputed( row : Int, path : String ) : Dynamic {

		if ( getters == null )
			throw "Read-only query column has no computed getters";
		return getters( @:privateAccess query.snapshotValue( index, row ), path );
	}

	public function readInt( row : Int, path : String ) : Int {

		var reader = ints.get( path );
		if ( reader == null ) ints.set( path, reader = query.intField( index, path ) );
		return reader( row );
	}

	public function readFloat( row : Int, path : String ) : Float {

		var reader = floats.get( path );
		if ( reader == null ) floats.set( path, reader = query.floatField( index, path ) );
		return reader( row );
	}

	public function readBool( row : Int, path : String ) : Bool {

		var reader = bools.get( path );
		if ( reader == null ) bools.set( path, reader = query.boolField( index, path ) );
		return reader( row );
	}

	public function readInt64( row : Int, path : String ) : hl.I64 {

		var reader = int64s.get( path );
		if ( reader == null ) int64s.set( path, reader = query.int64Field( index, path ) );
		return reader( row );
	}
}
#end
