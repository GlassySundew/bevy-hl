package bevy.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Type;
import haxe.macro.TypeTools;

/** Classifies HashLink instance payloads before code generation. */
class ComponentLayout {

	/** Scalar layout, or a module-qualified struct candidate to inspect after typing. */
	public static function candidate( type : Type ) : String {

		final resolved = representation( type );
		final scalar = scalarName( resolved );
		if ( scalar != "" ) return scalar;
		return switch resolved {
			case TInst( ref, [] ) if ( ref.get().meta.has( ":struct" ) ):
				final cls = ref.get();
				cls.module + ":" + className( cls );
			default: "";
		}
	}

	public static function finish( candidate : String ) : String {

		final separator = candidate.indexOf( ":" );
		if ( separator < 0 ) return candidate;
		final module = candidate.substr( 0, separator );
		final name = candidate.substr( separator + 1 );
		for ( type in Context.getModule( module ) ) {
			switch type {
				case TInst( ref, _ ) if ( className( ref.get() ) == name ):
					return pointerFreeStruct( type, [] ) ? name : "";
				default:
			}
		}
		return "";
	}

	static function className( cls : ClassType ) : String {

		return cls.pack.concat( [cls.name] ).join( "." );
	}

	public static inline function isPointerFreeStruct( cls : ClassType ) : Bool
		return pointerFreeClass( cls, [] );

	public static function representation( type : Type ) : Type {

		return switch type {
			case TType( ref, params ):
				final alias = ref.get();
				representation( TypeTools.applyTypeParameters( alias.type, alias.params, params ) );
			case TLazy( resolve ): representation( resolve() );
			case TMono( ref ) if ( ref.get() != null ): representation( ref.get() );
			case TAbstract( ref, params ) if ( ref.get().name != "Null" && !ref.get().meta.has( ":coreType" ) ):
				final abs = ref.get();
				representation( TypeTools.applyTypeParameters( abs.type, abs.params, params ) );
			default: type;
		}
	}

	public static function scalarName( type : Type ) : String {

		final name = TypeTools.toString( type );
		return switch name {
			case "Int", "Float", "Bool", "Single", "hl.UI8", "hl.UI16", "hl.I64": name;
			default: "";
		}
	}

	static function pointerFreeStruct( type : Type, stack : Array<ClassType> ) : Bool {

		final cls = switch type {
			case TInst( ref, _ ): ref.get();
			default: return false;
		};
		return pointerFreeClass( cls, stack );
	}

	static function pointerFreeClass( cls : ClassType, stack : Array<ClassType> ) : Bool {

		if ( !cls.meta.has( ":struct" ) || cls.isExtern || cls.isInterface || cls.interfaces.length != 0
			|| cls.params.length != 0 || stack.contains( cls ) )
			return false;
		final next = stack.concat( [cls] );
		final base = cls.superClass;
		if ( base != null && !pointerFreeStruct( TInst( base.t, base.params ), next ) )
			return false;
		for ( field in cls.fields.get() )
			if ( !pointerFreeField( field, next ) )
				return false;
		return true;
	}

	static function pointerFreeField( field : ClassField, stack : Array<ClassType> ) : Bool {

		if ( field.isExtern ) return true;
		switch field.kind {
			case FMethod( MethDynamic ): return false;
			case FMethod( _ ): return true;
			case FVar( AccCall | AccNever, AccCall | AccNever ) if ( !field.meta.has( ":isVar" ) ):
				return true;
			default:
		}
		final type = representation( field.type );
		return field.meta.has( ":packed" )
			? pointerFreeStruct( type, stack )
			: scalarName( type ) != "";
	}
}
#end
