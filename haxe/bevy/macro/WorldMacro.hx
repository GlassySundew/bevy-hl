package bevy.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypeTools;
import bevy.macro.ComponentTypeRegistry.RegisteredComponent;

class WorldMacro {
    public static function parentOf(world:Expr, child:Expr, kind:Expr):Expr {
        final name = relationshipName(kind);
        return macro $world.parentDynamic($child, $v{name});
    }

    public static function related(world:Expr, parent:Expr, kind:Expr):Expr {
        final name = relationshipName(kind);
        return macro $world.relatedDynamic($parent, $v{name});
    }

    public static function relatedCount(world:Expr, parent:Expr, kind:Expr):Expr {
        final name = relationshipName(kind);
        return macro $world.relatedCountDynamic($parent, $v{name});
    }

    static function relationshipName(expr:Expr):String {
        final printed = fieldChain(expr);
        if (printed == null) Context.error("Expected a relationship type", expr.pos);
        final type = Context.getType(printed);
        switch (type) {
            case TInst(ref, _) if (ref.get().meta.has(":bevyRelationship")):
            default: Context.error('$printed must be a class marked @:bevyRelationship', expr.pos);
        }
        return TypeTools.toString(type);
    }

    public static function add(world:Expr, entity:Expr, component:Expr):Expr {
        final info = componentFromValue(component);
        final id = info.id;
        return macro {
            final __bevyComponent = $component;
            $world.insertDynamic($entity, $id, __bevyComponent);
            __bevyComponent;
        };
    }

    public static function replace(world:Expr, entity:Expr, component:Expr):Expr {
        final info = componentFromValue(component);
        final id = info.id;
        return macro {
            final __bevyComponent = $component;
            $world.replaceDynamic($entity, $id, __bevyComponent);
            __bevyComponent;
        };
    }

    public static function addIfMissing(world:Expr, entity:Expr, component:Expr):Expr {
        final info = componentFromValue(component);
        final id = info.id;
        return macro {
            if (!$world.hasDynamic($entity, $id)) {
                final __bevyComponent = $component;
                $world.insertDynamic($entity, $id, __bevyComponent);
            }
        };
    }

    public static function get(world:Expr, entity:Expr, componentType:Expr):Expr {
        final info = componentFromTypeExpr(componentType);
        final id = info.id;
        final type = info.complexType;
        return macro (cast $world.getDynamic($entity, $id) : Null<$type>);
    }

    public static function has(world:Expr, entity:Expr, componentType:Expr):Expr {
        final info = componentFromTypeExpr(componentType);
        return macro $world.hasDynamic($entity, ${info.id});
    }

    public static function remove(world:Expr, entity:Expr, componentType:Expr):Expr {
        final info = componentFromTypeExpr(componentType);
        return macro $world.removeDynamic($entity, ${info.id});
    }

    public static function each(world:Expr, requiredExpr:Expr, callback:Expr, excludedExpr:Null<Expr>):Expr {
        final required = componentList(requiredExpr);
        final excluded = isNullExpr(excludedExpr) ? [] : componentList(cast excludedExpr);
        final requiredIds = required.map(info -> info.id);
        final excludedIds = excluded.map(info -> info.id);
        final requiredAssignments = [for (i in 0...requiredIds.length) macro __bevyRequired[$v{i}] = ${requiredIds[i]}];
        final excludedAssignments = [for (i in 0...excludedIds.length) macro __bevyExcluded[$v{i}] = ${excludedIds[i]}];

        final callArgs:Array<Expr> = [macro __bevyEntity];
        for (i in 0...required.length) {
            final type = required[i].complexType;
            final id = requiredIds[i];
            callArgs.push(macro (cast $world.getDynamic(__bevyEntity, $id) : $type));
        }

        return macro {
            final __bevyRequired = new hl.NativeArray<Int>($v{requiredIds.length});
            $b{requiredAssignments};
            final __bevyExcluded = new hl.NativeArray<Int>($v{excludedIds.length});
            $b{excludedAssignments};
            final __bevyQuery = bevy.Native.query_new(
                $world.nativeHandle,
                __bevyRequired,
                __bevyExcluded
            );
            if (__bevyQuery == null)
                throw "Could not create Bevy query";
            final __bevyQueryLength = bevy.Native.query_len(__bevyQuery);
            for (__bevyIndex in 0...__bevyQueryLength) {
                final __bevyEntity:bevy.Entity = new bevy.Entity(
                    bevy.Native.query_entity_at(__bevyQuery, __bevyIndex)
                );
                $callback($a{callArgs});
            }
            bevy.Native.query_close(__bevyQuery);
        };
    }

    public static function readOnlyComponent(scope:Expr, component:Expr):Expr {
        final info = componentFromTypeExpr(component);
        final view = ReadOnlyView.forComponent(info, component.pos);
        final type = view.type;
        final readerType = macro : Int -> $type;
        return macro (cast @:privateAccess $scope.componentById(${info.id}, $v{info.name}, ${view.getters}) : $readerType);
    }

    public static function query(world:Expr, requiredExpr:Expr, excludedExpr:Null<Expr>):Expr {
        final required = componentList(requiredExpr);
        final excluded = isNullExpr(excludedExpr) ? [] : componentList(cast excludedExpr);
        final requiredIds = required.map(info -> info.id);
        final excludedIds = excluded.map(info -> info.id);
        final requiredNames = required.map(info -> macro $v{info.name});
        final excludedNames = excluded.map(info -> macro $v{info.name});
        return macro new bevy.QueryBase(
            $world,
            [$a{requiredIds}],
            [$a{requiredNames}],
            [$a{excludedIds}],
            [$a{excludedNames}]
        );
    }

    static function componentList(expr:Expr):Array<RegisteredComponent> {
        return switch (expr.expr) {
            case EArrayDecl(values): values.map(componentFromTypeExpr);
            default:
                Context.error('Expected an array literal of component types, got `${haxe.macro.ExprTools.toString(expr)}`', expr.pos);
                [];
        }
    }

	static function isNullExpr( expr : Null<Expr> ) : Bool {

		if ( expr == null ) return true;
		return switch expr.expr {
			case EConst( CIdent( "null" ) ): true;
			case EParenthesis( inner ): isNullExpr( inner );
			default: false;
		}
	}

    static function componentFromValue(expr:Expr):RegisteredComponent {
        final type = switch (expr.expr) {
            case ENew(path, _): Context.resolveType(TPath(path), expr.pos);
            case ECheckType(_, complex) | EParenthesis({expr:ECheckType(_, complex)}):
                Context.resolveType(complex, expr.pos);
            default: Context.typeof(expr);
        }
        return componentInfo(type, expr.pos);
    }

    static function componentFromTypeExpr(expr:Expr):RegisteredComponent {
        final printed = fieldChain(expr);
        if (printed == null) {
            Context.error("Expected a component type", expr.pos);
            return componentInfo(Context.getType("Dynamic"), expr.pos);
        }
        try {
            return componentInfo(Context.getType(printed), expr.pos);
        } catch (_:Dynamic) {
            Context.error('Component type not found: $printed', expr.pos);
            return componentInfo(Context.getType("Dynamic"), expr.pos);
        }
    }

    static function componentInfo(type:Type, pos:Position):RegisteredComponent
        return ComponentTypeRegistry.register(type, pos);

    static function fieldChain(expr:Expr):Null<String> {
        return switch (expr.expr) {
            case EConst(CIdent(name)): name;
            case EField(parent, field):
                final prefix = fieldChain(parent);
                prefix == null ? null : '$prefix.$field';
            case EParenthesis(inner) | EDisplay(inner, _): fieldChain(inner);
            default: null;
        }
    }
}
#end
