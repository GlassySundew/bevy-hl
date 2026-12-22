package bevy.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;

/** Emits a static field so generated code resolves each type name only once. */
class TypeIdField {

	public static function resolve( kind : String, name : String, initializer : Expr ) : Expr {

		final pack = ["bevy", "generated"];
		final className = kind + "_" + haxe.io.Bytes.ofString( name ).toHex();
		final path = pack.concat( [className] );
		final qualifiedName = path.join( "." );
		try Context.getType( qualifiedName ) catch ( error : String ) {
			if ( error != 'Type not found \'$qualifiedName\'' ) throw error;
			final definition = macro class $className {
				public static final id : Int = $initializer;
			};
			definition.pack = pack;
			// The field depends on its catalog, so edits to its first caller do not
			// invalidate other callers that reference the same type.
			Context.defineType( definition, "bevy." + kind + "Catalog" );
		}
		return macro $p{path}.id;
	}
}
#end
