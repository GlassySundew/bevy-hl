package bevy;

/** Optional runtime factory table for channels registered before a world starts. */
@:noCompletion
class EventCatalog {

	static inline final RESOURCE_PREFIX = "bevy.event.type.";
	static final ids : Map<String, Int> = [];
	static var resourcesLoaded : Bool = false;
	static final factories : Array<Void -> IEventChannel> = [];

	public static function idForName( name : String ) : Int {

		if ( !resourcesLoaded ) {
			final resources = haxe.Resource.listNames().filter( name -> StringTools.startsWith( name, RESOURCE_PREFIX ) );
			resources.sort( Reflect.compare );
			for ( id => resource in resources )
				ids.set( resource.substr( RESOURCE_PREFIX.length ), id );
			resourcesLoaded = true;
		}
		final id = ids.get( name );
		if ( id == null ) throw 'Missing Bevy event descriptor for $name';
		return id;
	}

	public static function registerFactory( id : Int, factory : Void -> IEventChannel ) : Bool {

		while ( factories.length <= id ) factories.push( null );
		factories[id] = factory;
		return true;
	}

	public static function createChannels() : Array<Null<IEventChannel>> {

		final channels : Array<Null<IEventChannel>> = [];
		for ( id in 0...factories.length ) {
			final factory = factories[id];
			channels.push( factory == null ? null : factory() );
		}
		return channels;
	}

	public static function createChannel( id : Int ) : IEventChannel {

		final factory = factories[id];
		if ( factory == null ) throw 'Missing event channel factory for id $id';
		return factory();
	}

	public static inline function factoryCount() : Int return factories.length;
}
