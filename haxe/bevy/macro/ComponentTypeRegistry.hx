package bevy.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypeTools;

typedef RegisteredComponent = {
	final id : Expr;
	final name : String;
	final type : Type;
	final complexType : ComplexType;
	final sparse : Bool;
	final relationship : Bool;
	final layoutCandidate : String;
}

/** Emits named component descriptors and references to their runtime IDs. */
class ComponentTypeRegistry {

	static inline final RESOURCE_PREFIX = "bevy.component.type.";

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
			final name = resource.substr( RESOURCE_PREFIX.length );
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
		final display = Context.defined( "display" );
		final id = display
			? macro $v{DisplayTypeId.fromName( name )}
			: TypeIdField.resolve( "Component", name, macro bevy.ComponentCatalog.idForName( $v{name} ) );
		final component = create( type, name, id, pos );
		if ( !display ) bindDescriptorResource( component );
		return component;
	}

	static function create(
		type : Type,
		name : String,
		id : Expr,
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

	static function bindDescriptorResource( component : RegisteredComponent ) : Void {

		Context.addResource(
			RESOURCE_PREFIX + component.name,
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
