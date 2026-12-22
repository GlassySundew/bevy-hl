package bevy.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypeTools;

/** Emits named event descriptors and references to their runtime IDs. */
class EventTypeRegistry {

	static inline final RESOURCE_PREFIX = "bevy.event.type.";

	public static function register( type : Type ) : Expr {

		final name = TypeTools.toString( type );
		if ( Context.defined( "display" ) )
			return macro $v{DisplayTypeId.fromName( name )};
		Context.addResource( RESOURCE_PREFIX + name, haxe.io.Bytes.alloc( 0 ) );
		return TypeIdField.resolve( "Event", name, macro bevy.EventCatalog.idForName( $v{name} ) );
	}
}
#end
