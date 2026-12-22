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

	static inline final RESOURCE_PREFIX = "bevy.component.type.";
	static final definitions : Array<Null<ComponentDefinition>> = [];
	static final ids : Map<String, Int> = [];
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

	public static function idForName( name : String ) : Int {

		loadResources();
		final id = ids.get( name );
		if ( id == null ) throw 'Missing Bevy component descriptor for $name';
		return id;
	}

	static function loadResources() : Void {

		if ( resourcesLoaded ) return;
		final resources = haxe.Resource.listNames().filter( name -> StringTools.startsWith( name, RESOURCE_PREFIX ) );
		resources.sort( Reflect.compare );
		for ( resource in resources ) {
			final name = resource.substr( RESOURCE_PREFIX.length );
			final payload = haxe.Resource.getString( resource );
			final separator = payload == null ? -1 : payload.indexOf( "\n" );
			if ( separator < 3 || payload.charAt( 0 ) != "v" || payload.substr( separator + 1 ) != name )
				throw 'Invalid Bevy component resource $resource';
			final id = definitions.length;
			register( id, name, payload.charAt( 1 ) == "1", payload.charAt( 2 ) == "1", payload.substring( 3, separator ) );
			ids.set( name, id );
		}
		resourcesLoaded = true;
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
