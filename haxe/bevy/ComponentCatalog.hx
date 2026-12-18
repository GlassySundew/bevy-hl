package bevy;

typedef ComponentDefinition = {
	final name : String;
	final sparse : Bool;
	final relationship : Bool;
	final layout : String;
}

/** Runtime component descriptors restored from resources attached to typed modules. */
@:noCompletion
class ComponentCatalog {

	static inline final RESOURCE_PREFIX = "bevy.component.dense.";
	static final definitions : Array<Null<ComponentDefinition>> = [];
	static var resourcesLoaded : Bool = false;

	public static function register( id : Int, name : String, sparse : Bool, ?relationship : Bool = false, ?layout : String = "" ) : Bool {

		while ( definitions.length <= id ) definitions.push( null );
		final existing = definitions[id];
		if ( existing != null && ( existing.name != name || existing.sparse != sparse
			|| existing.relationship != relationship || existing.layout != layout ) )
			throw 'Conflicting component descriptor for compile-time id $id';
		definitions[id] = { name: name, sparse: sparse, relationship: relationship, layout: layout };
		return true;
	}

	static function loadResources() : Void {

		if ( resourcesLoaded ) return;
		resourcesLoaded = true;
		for ( resourceName in haxe.Resource.listNames() ) {
			if ( !StringTools.startsWith( resourceName, RESOURCE_PREFIX ) ) continue;
			final suffix = resourceName.substr( RESOURCE_PREFIX.length );
			final separator = suffix.indexOf( "." );
			final id = Std.parseInt(
				separator < 0 ? suffix : suffix.substr( 0, separator )
			);
			final bytes = haxe.Resource.getBytes( resourceName );
			if ( id == null || bytes == null || bytes.length == 0 )
				throw 'Invalid Bevy component resource $resourceName';
			final payload = bytes.toString();
			if ( payload.charAt( 0 ) == "v" ) {
				final separator = payload.indexOf( "\n" );
				if ( separator < 3 ) throw 'Invalid Bevy component resource $resourceName';
				register( id, payload.substr( separator + 1 ), payload.charAt( 1 ) == "1",
					payload.charAt( 2 ) == "1", payload.substring( 3, separator ) );
				continue;
			}
			final hasKind = payload.length > 1 && (payload.charAt(1) == "0" || payload.charAt(1) == "1");
			register(id, payload.substr(hasKind ? 2 : 1), payload.charAt(0) == "1",
				hasKind && payload.charAt(1) == "1");
		}
	}

	public static function get( id : Int ) : Null<ComponentDefinition> {

		loadResources();
		return id >= 0 && id < definitions.length ? definitions[id] : null;
	}

	public static function all() : Array<Null<ComponentDefinition>> {

		loadResources();
		return definitions;
	}
}
