package bevy.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypeTools;

typedef RegisteredComponent = {
	final id : Int;
	final name : String;
	final type : Type;
	final complexType : ComplexType;
	final sparse : Bool;
	final relationship : Bool;
	final layoutCandidate : String;
}

/** Dense component IDs recovered from resources when compiler modules are reused. */
class ComponentTypeRegistry {

	static inline final RESOURCE_PREFIX = "bevy.component.dense.";

	public static function configure() : Void {

		final output = Context.definedValue( "bevy_component_report" );
		if ( Context.defined( "display" ) ) return;
		// Finalize the candidate resources from both fresh and cached modules.
		Context.onAfterTyping( _ -> finalizeLayouts() );
		if ( output != null ) Context.onAfterGenerate( () -> writeReport( output ) );
	}

	static function finalizeLayouts() : Void {

		final layouts : Map<String, String> = [];
		for ( resource => bytes in Context.getResources() ) {
			if ( !StringTools.startsWith( resource, RESOURCE_PREFIX ) ) continue;
			final payload = bytes.toString();
			if ( payload.charAt( 0 ) != "v" ) continue;
			final end = payload.indexOf( "\n" );
			final candidate = payload.substring( 3, end );
			if ( candidate.indexOf( ":" ) < 0 ) continue;
			if ( !layouts.exists( candidate ) )
				layouts.set( candidate, ComponentLayout.finish( candidate ) );
			final descriptor = payload.substr( 0, 3 ) + layouts.get( candidate ) + payload.substr( end );
			Context.addResource( resource, haxe.io.Bytes.ofString( descriptor ) );
		}
	}

	static function writeReport( output : String ) : Void {

		final status : Map<String, Bool> = [];
		for ( resource => bytes in Context.getResources() ) {
			if ( !StringTools.startsWith( resource, RESOURCE_PREFIX ) ) continue;
			final name = descriptorName( bytes );
			if ( name == null ) continue;
			final payload = bytes.toString();
			status.set( name, payload.charAt( 0 ) == "v" && payload.indexOf( "\n" ) > 3 );
		}
		final names = [for ( name in status.keys() ) name];
		names.sort( Reflect.compare );
		final rows = ["component\tunmanaged"];
		for ( name in names ) rows.push( name + "\t" + status.get( name ) );
		final report = rows.join( "\n" ) + "\n";
		if ( output == "" || output == "1" || output == "true" )
			Sys.print( report );
		else
			sys.io.File.saveContent( output, report );
	}

	public static function register( type : Type, pos : Position ) : RegisteredComponent {

		// A get() result is nullable because components can be absent. Its
		// non-null values still belong to the original component ID.
		type = switch type {
			case TAbstract( ref, [value] ) if ( ref.get().name == "Null" && ref.get().pack.length == 0 ): value;
			default: type;
		};
		final name = TypeTools.toString( type );
		if ( Context.defined( "display" ) )
			return create(
				type,
				name,
				DisplayTypeId.fromName( name ),
				pos
			);

		final resources = Context.getResources();
		var recoveredId : Null<Int> = null;
		final occupied : Map<Int, String> = [];
		for ( resource => bytes in resources ) {
			if ( !StringTools.startsWith( resource, RESOURCE_PREFIX ) ) continue;
			final id = resourceId( resource );
			final registeredName = descriptorName( bytes );
			if ( id == null || registeredName == null )
				Context.error( 'Invalid Bevy component resource $resource', pos );
			final occupiedName = occupied.get( id );
			if ( occupiedName != null && occupiedName != registeredName )
				Context.error(
					'Component ID $id is shared by $occupiedName and $registeredName',
					pos
				);
			occupied.set( id, registeredName );
			if ( registeredName == name ) {
				if ( recoveredId != null && recoveredId != id )
					Context.error( 'Component $name has IDs $recoveredId and $id', pos );
				recoveredId = id;
			}
		}

		var assignedId : Int;
		if ( recoveredId != null ) {
			assignedId = recoveredId;
		} else {
			assignedId = 0;
			while ( occupied.exists( assignedId ) )assignedId++;
		}
		final component = create( type, name, assignedId, pos );
		bindDescriptorResource( component );
		return component;
	}

	static function create(
		type : Type,
		name : String,
		id : Int,
		pos : Position
	) : RegisteredComponent {

		final complexType = TypeTools.toComplexType( type );
		if ( complexType == null ) Context.error( 'Unsupported component type $name', pos );
		final component : RegisteredComponent = {
			id : id,
			name : name,
			type : type,
			complexType : complexType,
			sparse : hasSparseMetadata( type ),
			relationship : hasRelationshipMetadata( type ),
			layoutCandidate : ComponentLayout.candidate( type )
		};
		return component;
	}

	static function resourceId( resource : String ) : Null<Int> {

		final suffix = resource.substr( RESOURCE_PREFIX.length );
		final separator = suffix.indexOf( "." );
		return Std.parseInt( separator < 0 ? suffix : suffix.substr( 0, separator ) );
	}

	static function resourceName( id : Int ) : String {

		final module = Context.getLocalModule();
		final moduleId = haxe.crypto.Crc32.make( haxe.io.Bytes.ofString( module ) );
		return RESOURCE_PREFIX + id + "." + StringTools.hex( moduleId, 8 );
	}

	static function descriptorName( bytes : Null<haxe.io.Bytes> ) : Null<String> {

		if ( bytes == null || bytes.length == 0 )
			return null;
		final payload = bytes.toString();
		if ( payload.charAt( 0 ) == "v" )
			return payload.substr( payload.indexOf( "\n" ) + 1 );
		return
			(
				payload.length > 1
				&& ( payload.charAt( 1 ) == "0" || payload.charAt( 1 ) == "1" )
			)
				? payload.substr( 2 )
				: payload.substr( 1 );
	}

	static function bindDescriptorResource( component : RegisteredComponent ) : Void {

		Context.addResource(
			resourceName( component.id ),
			haxe.io.Bytes.ofString(
				"v" + ( component.sparse ? "1" : "0" )
				+ ( component.relationship ? "1" : "0" ) + component.layoutCandidate + "\n" + component.name
			)
		);
	}

	static function hasSparseMetadata( type : Type ) : Bool {

		return switch ( type ) {
			case TInst( ref, _ ):
				ref.get().meta.has( ":bevySparseSet" );
			case TEnum( ref, _ ):
				ref.get().meta.has( ":bevySparseSet" );
			case TAbstract( ref, _ ):
				ref.get().meta.has( ":bevySparseSet" );
			case TType( ref, _ ):
				ref.get().meta.has( ":bevySparseSet" )
				|| hasSparseMetadata( Context.follow( type ) );
			default: false;
		}
	}

	static function hasRelationshipMetadata( type : Type ) : Bool {

		return switch ( type ) {
			case TInst( ref, _ ) if ( ref.get().meta.has( ":bevyRelationship" ) ):

				final target = Lambda.find(
					ref.get().fields.get(),
					field -> field.name == "target"
				);
				if (
					target == null
					|| TypeTools.toString( Context.follow( target.type ) ) != "bevy.Entity"
				)
					Context.error(
						'Relationship ${ref.get().name} needs a target:bevy.Entity field',
						ref.get().pos
					);
				if ( switch target.kind {
						case FVar( _, AccCtor ): false;
						default: true;
					} )
					Context.error(
						'Relationship ${ref.get().name} target must be final',
						target.pos
					);

				true;
			default:

				false;
		}
	}
}
#end
