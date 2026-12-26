#if macro
import haxe.macro.Context;
import haxe.macro.Type;
import haxe.macro.TypeTools;
import plugin.TypeTools as Plugin;

/** Supply the plugin's existing host calls from the macro VM. */
class ProbeContext {
	public static final types = {toString: TypeTools.toString};
	public static final follow = Context.follow;
	public static final followWithAbstracts = Context.followWithAbstracts;
	public static final toComplexType = Context.toComplexType;
	public static final unify = Context.unify;
	public static final getPosInfos = Context.getPosInfos;
}
#end

/** Compare callback inputs, output shapes and observable wrapper identity on real compiler types. */
class TypeToolsParity {
	#if macro
	static final failures:Array<String> = [];

	static function nullMap(map:(Type, Type->Type) -> Type):String {
		try {
			return show(map(null, _ -> throw "unexpected callback"));
		} catch (e:String) {
			return e;
		}
	}

	static function compare(label:String, stock:String, plugin:String):Void {
		if (stock != plugin)
			failures.push('$label expected $stock, got $plugin');
	}

	/** Plugin-created anonymous refs cannot be sent to the stock compiler printer. */
	static function show(t:Type):String {
		if (t == null)
			return "null";
		return switch t {
			case TAnonymous(a): [for (field in a.get().fields) field.name + ":" + show(field.type)].join(",");
			case TMono(m): "mono(" + show(m.get()) + ")";
			case TLazy(_): "lazy";
			case _: TypeTools.toString(t);
		};
	}

	static function visits(t:Type, iter:(Type, Type->Void) -> Void):String {
		final seen = [];
		iter(t, child -> seen.push(show(child)));
		return seen.join(" / ");
	}

	static function mapped(t:Type, map:(Type, Type->Type) -> Type, replacement:Null<Type>):String {
		final seen = [];
		final result = map(t, child -> {
			seen.push(show(child));
			return replacement == null ? child : replacement;
		});
		return seen.join(" / ") + " => " + show(result) + " same=" + (result == t);
	}

	static function check(t:Type, parameter:TypeParameter):Void {
		final label = show(t);
		final int = Context.getType("Int");
		compare('iter $label', visits(t, TypeTools.iter), visits(t, Plugin.iter));
		for (replacement in [null, int])
			compare('map $label', mapped(t, TypeTools.map, replacement), mapped(t, Plugin.map, replacement));
		compare('apply $label', show(TypeTools.applyTypeParameters(t, [parameter], [int])), show(Plugin.applyTypeParameters(t, [parameter], [int])));
	}

	static function field(f:Null<ClassField>):String
		return f == null ? "missing" : f.name + "@" + Context.getPosInfos(f.pos).min + ":" + show(f.type);

	static function lookup(c:ClassType):Void {
		for (name in ["value", "inherited", "label", "local", "shared", "new", "missing"]) {
			compare('find $name', field(TypeTools.findField(c, name)), field(Plugin.findField(c, name)));
			compare('static $name', field(TypeTools.findField(c, name, true)), field(Plugin.findField(c, name, true)));
		}
	}
	#end

	static macro function run():haxe.macro.Expr {
		final get = Context.getType;
		final subject = get("Subject");
		final cls = TypeTools.getClass(subject);
		lookup(cls);
		final param = cls.params[0];
		final t = param.t;
		final str = get("String");
		final lazy = TypeTools.findField(cls, "inferred").type;
		if (!lazy.match(TLazy(_)))
			throw "Expected an unforced compiler lazy type";
		final bound = Context.makeMonomorph();
		if (!Context.unify(bound, t))
			throw "Could not bind monomorph";
		final choice = get("Subject.Choice");
		compare("null map", nullMap(TypeTools.map), nullMap(Plugin.map));
		final inferred = TypeTools.findField(cls, "count", true).type;
		for (wrapped in [
			bound,
			inferred,
			Context.follow(Context.typeof(macro Subject)),
			Context.follow(Context.typeof(macro Subject.Choice)),
			Context.follow(Context.typeof(macro Subject.SampleAbs))
		])
			compare("wrapped module", Std.string(TypeTools.toModuleType(wrapped)), Std.string(Plugin.toModuleType(wrapped)));
		final named:Array<Type> = [
			switch subject {
				case TInst(c, _):
					TInst(c, [t]);
				case _:
					throw "class";
			},
			switch choice {
				case TEnum(e, _):
					TEnum(e, [t, str]);
				case _:
					throw "enum";
			},
			switch get("Subject.Pair") {
				case TType(d, _):
					TType(d, [str, t]);
				case _:
					throw "alias";
			},
			switch get("Null") {
				case TAbstract(a, _):
					TAbstract(a, [t]);
				case _:
					throw "abstract";
			},
			str,
			get("Int"),
			get("Subject.Alias")
		];
		for (item in named) {
			check(item, param);
			compare("module " + show(item), Std.string(TypeTools.toModuleType(item)), Std.string(Plugin.toModuleType(item)));
		}
		compare("class alias", TypeTools.getClass(get("Subject.Alias")).name, Plugin.getClass(get("Subject.Alias")).name);
		compare("enum", TypeTools.getEnum(choice).name, Plugin.getEnum(choice).name);
		final fn = TFun([{name: "first", opt: false, t: t}, {name: "second", opt: true, t: str}], TDynamic(t));
		for (item in [Context.makeMonomorph(), bound, fn, TDynamic(null), TDynamic(t), lazy])
			check(item, param);
		for (name in ["Fields", "SortedFields", "MixedFields"])
			switch get("Subject." + name) {
				case TType(d, _):
					final decl = d.get();
					check(decl.type, decl.params[0]);
				case _:
					throw "anonymous fields";
			}
		switch get("Subject.ExtendedFields") {
			case TType(d, _):
				final decl = d.get();
				final int = Context.getType("Int");
				compare("extended map result", show(TypeTools.map(decl.type, child -> child == decl.params[0].t ? int : child)),
					show(Plugin.map(decl.type, child -> child == decl.params[0].t ? int : child)));
			case _:
				throw "extended anonymous fields";
		}
		if (failures.length > 0)
			throw failures.join("\n");
		return macro {};
	}

	static function main()
		run();
}
