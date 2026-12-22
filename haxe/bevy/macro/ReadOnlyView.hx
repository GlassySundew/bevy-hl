package bevy.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypeTools;

typedef SnapshotView = {
	final type : ComplexType;
	final project : Null<Expr -> Expr>;
}

typedef BorrowedView = {
	final type : ComplexType;
	final getters : Expr;
}

private typedef SnapshotField = {
	final name : String;
	final type : ComplexType;
	final read : Expr -> Expr;
	final computed : Bool;
	final ?method : ClassField;
}

/** Generates the same read-only properties for borrowed and snapshot components. */
class ReadOnlyView {

	public static function forComponent( component : ComponentTypeRegistry.RegisteredComponent,
		pos : Position ) : BorrowedView {

		if ( !Context.defined( "bevy_inline_components" ) )
			Context.error( "Typed read-only access requires -D bevy_inline_components", pos );
		final candidate = component.layoutCandidate;
		if ( candidate == "" ) Context.error( 'Read-only access requires an inline component: ${component.name}', pos );
		if ( !Context.defined( "display" ) ) Context.onGenerate( _ -> {
			if ( ComponentLayout.finish( candidate ) == "" )
				Context.error( 'Read-only access requires an inline component: ${component.name}', pos );
		} );
		return {
			type: view( component.type, "", [], true, pos ),
			getters: getterReader( component, pos )
		};
	}

	static function getterReader( component : ComponentTypeRegistry.RegisteredComponent, pos : Position ) : Expr {

		final representation = ComponentLayout.representation( component.type );
		final sourceType = TypeTools.toComplexType( representation );
		final cases : Array<Case> = [];
		collectGetterCases( representation, "", macro __bevyComponent, [], pos, cases );
		if ( cases.length == 0 )
			return macro null;
		final dispatch = {expr: ESwitch( macro path, cases, macro throw 'Unknown Bevy getter $path' ), pos: pos};
		return macro function ( copy : Dynamic, path : String ) : Dynamic {
			final __bevyComponent = ( cast copy : $sourceType );
			return $dispatch;
		};
	}

	static function collectGetterCases( type : Type, prefix : String, source : Expr,
		stack : Array<ClassType>, pos : Position, cases : Array<Case> ) : Void {

		switch type {
			case TInst( ref, _ ) if ( !stack.contains( ref.get() ) ):
				final cls = ref.get();
				final ancestors = stack.concat( [cls] );
				for ( field in computedFields( cls ) ) {
					final access = {expr: EField( source, field.name ), pos: pos};
					cases.push( {
						values: [macro $v{fieldPath( prefix, field.name )}],
						expr: macro ( $access : Dynamic )
					} );
				}
				for ( field in methodFields( cls ) ) {
					final invoke = methodInvoker( field, source, pos );
					cases.push( {values: [macro $v{fieldPath( prefix, field.name )}],
						expr: macro ( $invoke : Dynamic )} );
				}
				for ( field in storedFields( cls ) ) {
					if ( !field.meta.has( ":packed" ) ) continue;
					final access = {expr: EField( source, field.name ), pos: pos};
					collectGetterCases( ComponentLayout.representation( field.type ),
						fieldPath( prefix, field.name ), access, ancestors, pos, cases );
				}
			default:
		}
	}

	public static function forSnapshot( component : ComponentTypeRegistry.RegisteredComponent,
		sourceType : ComplexType, pos : Position ) : SnapshotView {

		final type = ComponentLayout.representation( component.type );
		if ( snapshotNeedsProjection( type, [] ) ) {
			// A generated module cannot name a private class. Read its fields in the
			// listener's module, where the component's original type is available.
			final projection = snapshotProjection( type, [], pos );
			return {
				type: projection.type,
				project: value -> macro {
					final __bevySnapshot = ( cast $value : $sourceType );
					${projection.read( macro __bevySnapshot )};
				}
			};
		}
		return {type: view( component.type, "", [], false, pos ), project: null};
	}

	static function snapshotNeedsProjection( type : Type, stack : Array<ClassType> ) : Bool {

		return switch type {
			case TInst( ref, _ ) if ( !stack.contains( ref.get() ) ):
				final cls = ref.get();
				final ancestors = stack.concat( [cls] );
				cls.isPrivate || Lambda.exists( storedFields( cls ), field ->
					field.meta.has( ":packed" )
					&& snapshotNeedsProjection( ComponentLayout.representation( field.type ), ancestors ) );
			default: false;
		}
	}

	static function snapshotProjection( type : Type, stack : Array<ClassType>, pos : Position )
		: {type : ComplexType, read : Expr -> Expr} {

		final cls = switch type {
			case TInst( ref, _ ): ref.get();
			default: return {type: TypeTools.toComplexType( type ), read: value -> macro cast $value};
		};
		final fields : Array<SnapshotField> = [];
		final ancestors = stack.concat( [cls] );
		for ( field in storedFields( cls ) ) {
			final normalized = ComponentLayout.representation( field.type );
			final include = if ( field.meta.has( ":packed" ) ) switch normalized {
				case TInst( ref, _ ): !ancestors.contains( ref.get() );
				default: false;
			} else ComponentLayout.scalarName( normalized ) != "";
			if ( !include ) continue;
			final projection = snapshotProjection( normalized, ancestors, pos );
			final name = field.name;
			fields.push( {name: name, type: projection.type, computed: false, read: value ->
				projection.read( {expr: EField( value, name ), pos: pos} )} );
		}
		for ( field in computedFields( cls ) ) {
			final name = field.name;
			fields.push( {name: name, type: TypeTools.toComplexType( field.type ), computed: true, read: value -> {
				final access = {expr: EField( value, name ), pos: pos};
				return macro () -> $access;
			}} );
		}
		for ( field in methodFields( cls ) ) {
			final name = field.name;
			fields.push( {name: name, type: macro : Dynamic, computed: true, method: field, read: value -> {
				final invoke = methodInvoker( field, macro @:privateAccess bevy.ReadOnlyStruct.copy( $value ), pos );
				return macro () -> $invoke;
			}} );
		}
		final shape = ComplexType.TAnonymous( [for ( field in fields )
			{name: field.name, kind: FProp( "default", "never",
				field.computed ? TFunction( [], field.type ) : field.type ), pos: pos}] );
		final projectedType = Lambda.exists( fields, field -> field.computed )
			? projectionView( type, shape, fields, pos )
			: shape;
		return {
			type: projectedType,
			read: value -> {
				final record = {expr: EObjectDecl( [for ( field in fields )
					{field: field.name, expr: field.read( value )}] ), pos: pos};
				return macro ( cast ( $record : $shape ) : $projectedType );
			}
		};
	}

	static function projectionView( type : Type, shape : ComplexType, members : Array<SnapshotField>,
		pos : Position ) : ComplexType {

		final owner = Context.getLocalModule();
		final name = "ReadOnly_" + haxe.crypto.Sha256.encode( TypeTools.toString( type ) + "/projection/" + owner );
		final pack = ["bevy", "generated"];
		final path : TypePath = {pack: pack, name: name};
		try {
			Context.getType( pack.concat( [name] ).join( "." ) );
			return TPath( path );
		} catch ( _ : Dynamic ) {}
		final fields : Array<Field> = [];
		for ( member in members ) {
			final access = {expr: EField( macro this, member.name ), pos: pos};
			if ( member.method == null )
				addProperty( fields, member.name, member.type, member.computed ? macro $access() : access, pos );
			else
				addMethod( fields, member.method, macro $access(), pos );
		}
		Context.defineType( {pack: pack, name: name, pos: pos, kind: TDAbstract( shape ), fields: fields,
			meta: [{name: ":noCompletion", pos: pos}]}, owner );
		return TPath( path );
	}

	static function view( type : Type, prefix : String, stack : Array<ClassType>, borrowed : Bool,
		pos : Position ) : ComplexType {

		final storageType = ComponentLayout.representation( type );
		final scalar = ComponentLayout.scalarName( storageType ) != "";
		final owner = Context.getLocalModule();
		final identity = TypeTools.toString( storageType ) + "/" + prefix + "/" + owner + "/" + borrowed;
		final pack = ["bevy", "generated"];
		final name = "ReadOnly_" + haxe.crypto.Sha256.encode( identity );
		final path : TypePath = {pack: pack, name: name};
		// Resolve the declared scalar type in the caller's module, including private abstracts.
		if ( scalar ) path.params = [TPType( TypeTools.toComplexType( type ) )];
		final qualified = pack.concat( [name] ).join( "." );
		try {
			Context.getType( qualified );
			return TPath( path );
		} catch ( _ : Dynamic ) {}
		final fields : Array<Field> = [];
		switch storageType {
			case TInst( ref, _ ):
				addFields( ref.get(), prefix, stack, borrowed, pos, fields );
			default:
				addScalar( fields, "value", prefix, storageType, borrowed, macro this, pos, macro : Value );
		}
		final underlying = borrowed ? macro : bevy.ReadOnlyComponent : TypeTools.toComplexType( storageType );
		if ( underlying == null ) Context.error( 'Unsupported read-only component: $type', pos );
		Context.defineType( {
			pack: pack,
			name: name,
			pos: pos,
			kind: TDAbstract( underlying ),
			params: scalar ? [{name: "Value"}] : [],
			meta: [{name: ":noCompletion", pos: pos}],
			fields: fields
		}, owner );
		return TPath( path );
	}

	static function addFields( cls : ClassType, prefix : String, stack : Array<ClassType>, borrowed : Bool,
		pos : Position, fields : Array<Field> ) : Void {

		if ( stack.contains( cls ) ) return;
		final ancestors = stack.concat( [cls] );
		for ( field in storedFields( cls ) ) {
			final path = fieldPath( prefix, field.name );
			final type = ComponentLayout.representation( field.type );
			final value = {expr: EField( macro this, field.name ), pos: pos};
			if ( field.meta.has( ":packed" ) ) {
				switch type {
					case TInst( ref, _ ) if ( !ancestors.contains( ref.get() ) ):
						final nested = view( type, path, ancestors, borrowed, pos );
						final read = borrowed ? macro cast this : macro cast $value;
						addProperty( fields, field.name, nested, read, pos );
					default:
				}
			} else {
				addScalar( fields, field.name, path, type, borrowed, value, pos );
			}
		}
		for ( field in computedFields( cls ) ) {
			final path = fieldPath( prefix, field.name );
			final read = borrowed ? macro this.computed( $v{path} ) : {expr: EField( macro this, field.name ), pos: pos};
			addProperty( fields, field.name, TypeTools.toComplexType( field.type ), macro cast $read, pos );
		}
		for ( field in methodFields( cls ) ) {
			final path = fieldPath( prefix, field.name );
			final method = borrowed
				? macro this.computed( $v{path} )
				: methodInvoker( field, macro @:privateAccess bevy.ReadOnlyStruct.copy( this ), pos );
			addMethod( fields, field, method, pos );
		}
	}

	static function methodInvoker( field : ClassField, source : Expr, pos : Position ) : Expr {

		// Compile the actual method call against the component type. Casting a
		// bound HashLink method to a different function signature can misbox structs.
		return switch Context.follow( field.type ) {
			case TFun( args, result ):
				final method = {expr: EField( source, field.name ), pos: pos};
				final values = [for ( index => arg in args ) invocationArgument( index, arg.t, arg.opt, pos )];
				final call = macro $method( $a{values} );
				final body = TypeTools.toString( result ) == "Void"
					? macro { $call; return null; }
					: macro return ( $call : Dynamic );
				macro function ( __bevyArguments : Array<Dynamic> ) : Dynamic $body;
			default: throw 'Expected method type for ${field.name}';
		};
	}

	static function invocationArgument( index : Int, type : Type, optional : Bool, pos : Position ) : Expr {

		final value = macro __bevyArguments[$v{index}];
		return switch Context.follow( type ) {
			case TAbstract( ref, _ ) if ( ref.get().module == "haxe.Rest" ):
				final rest = TypeTools.toComplexType( type );
				{expr: EUnop( OpSpread, false, macro ( cast $value : $rest ) ), pos: pos};
			default:
				if ( optional && ComponentLayout.scalarName( ComponentLayout.representation( type ) ) != "" ) {
					final scalar = TypeTools.toComplexType( type );
					macro ( cast $value : Null<$scalar> );
				} else {
					macro cast $value;
				}
		};
	}

	static function methodFields( cls : ClassType ) : Array<ClassField> {

		if ( !ComponentLayout.isPointerFreeStruct( cls ) ) return [];
		final fields = cls.superClass == null ? [] : methodFields( cls.superClass.t.get() );
		for ( field in cls.fields.get() )
			if ( field.isPublic && !field.isExtern )
				switch field.kind {
					case FMethod( _ ):
						final index = Lambda.findIndex( fields, item -> item.name == field.name );
						if ( index < 0 ) fields.push( field );
						else fields[index] = field;
					default:
				}
		return fields;
	}

	static function visibleMethodType( type : Type ) : ComplexType {

		// A generated module cannot mention private component classes in a signature.
		final resolved = Context.follow( type );
		return switch resolved {
			case TInst( ref, _ ) if ( switch ref.get().kind { case KTypeParameter( _ ): true; default: false; } ):
				TPath( {pack: [], name: ref.get().name} );
			case TInst( ref, _ ) if ( ref.get().isPrivate ): macro : Dynamic;
			case TEnum( ref, _ ) if ( ref.get().isPrivate ): macro : Dynamic;
			case TAbstract( ref, _ ) if ( ref.get().isPrivate ): macro : Dynamic;
			default: TypeTools.toComplexType( resolved );
		};
	}

	static function addMethod( fields : Array<Field>, method : ClassField, receiver : Expr, pos : Position ) : Void {

		if ( Lambda.exists( fields, field -> field.name == method.name ) ) return;
		switch Context.follow( method.type ) {
			case TFun( args, result ):
				final parameters = [for ( index => arg in args )
					{name: '__bevyArg$index', type: visibleMethodType( arg.t ), opt: arg.opt}];
				final values = [for ( arg in parameters ) macro $i{arg.name}];
				final call = macro ( cast $receiver : Array<Dynamic> -> Dynamic )( [$a{values}] );
				final body = TypeTools.toString( result ) == "Void" ? macro { $call; } : macro return cast $call;
				fields.push( {name: method.name, pos: pos, access: [APublic, AInline],
					kind: FFun( {args: parameters, ret: visibleMethodType( result ), expr: body,
						params: [for ( param in method.params ) methodTypeParam( param )]} )} );
			default:
		}
	}

	static function methodTypeParam( param : TypeParameter ) : TypeParamDecl {

		final constraints = switch param.t {
			case TInst( ref, _ ): switch ref.get().kind {
				case KTypeParameter( types ): types.map( visibleMethodType );
				default: [];
			}
			default: [];
		};
		return {name: param.name, constraints: constraints,
			defaultType: param.defaultType == null ? null : visibleMethodType( param.defaultType )};
	}

	static inline function fieldPath( prefix : String, name : String ) : String
		return prefix == "" ? name : prefix + "." + name;

	static function computedFields( cls : ClassType ) : Array<ClassField> {

		final fields = cls.superClass == null ? [] : computedFields( cls.superClass.t.get() );
		for ( field in cls.fields.get() )
			if ( field.isPublic && !field.isExtern )
				switch field.kind {
					case FVar( AccCall, _ ): fields.push( field );
					default:
				}
		return fields;
	}

	static function storedFields( cls : ClassType ) : Array<ClassField> {

		final fields = cls.superClass == null ? [] : storedFields( cls.superClass.t.get() );
		for ( field in cls.fields.get() )
			if ( field.isPublic && !field.isExtern )
				switch field.kind {
					case FVar( AccNormal | AccCtor, _ ): fields.push( field );
					default:
				}
		return fields;
	}

	static function addScalar( fields : Array<Field>, name : String, path : String, type : Type,
		borrowed : Bool, value : Expr, pos : Position, ?valueType : ComplexType ) : Void {

		final reader = switch ComponentLayout.scalarName( type ) {
			case "Int" | "hl.UI8" | "hl.UI16": "int";
			case "Float" | "Single": "float";
			case "Bool": "bool";
			case "hl.I64": "int64";
			default: return;
		};
		final result = TypeTools.toComplexType( type );
		final call : Expr = {
			expr: ECall( {expr: EField( macro this, reader ), pos: pos}, [macro $v{path}] ),
			pos: pos
		};
		final read = borrowed ? macro ( $call : $result ) : value;
		addProperty( fields, name, valueType == null ? result : valueType, macro cast $read, pos );
	}

	static function addProperty( fields : Array<Field>, name : String, type : ComplexType, read : Expr,
		pos : Position ) : Void {

		fields.push( {name: name, pos: pos, access: [APublic], kind: FProp( "get", "never", type )} );
		fields.push( {
			name: "get_" + name,
			pos: pos,
			access: [AInline],
			kind: FFun( {args: [], ret: type, expr: macro return $read} )
		} );
	}
}
#end
