import haxe.macro.Context;
import haxe.macro.Type;

private typedef Observation = {
	final key:String;
	final value:Null<String>;
	final ?error:String;
}

/** Run the same probes in the stock macro and the interpreted hxhx plugin. */
class GeneratorInputSnapshot {
	final records:Array<Observation> = [];
	final events:Array<String> = [];
	final locals = new Map<String, Array<Int>>();

	public function new() {}

	function put(key:String, value:Null<String>):Void {
		records.push({key: key, value: value});
	}

	/** A rejected request is distinct from a successful null result. */
	function probe(key:String, read:() -> Null<String>):Void {
		try {
			put(key, read());
		} catch (error:haxe.Exception) {
			records.push({key: key, value: null, error: error.message});
		}
	}

	public function save(out:String):Void {
		put("hooks.order", events.join(" > "));
		records.sort((a, b) -> compare(a.key, b.key));
		sys.io.File.saveContent(out, haxe.Json.stringify({records: records}, null, "  "));
	}

	static function compare(a:String, b:String):Int
		return a < b ? -1 : a > b ? 1 : 0;

	static function names(types:Array<BaseType>):String {
		final list = [for (t in types) if (t.module == "Main") t.name];
		list.sort(compare);
		return list.join(",");
	}

	/** Retain the actual onGenerate references. Haxe can change constructor bodies before onAfterGenerate. */
	public function install(onExport:Void->Void, finish:Void->Void):Void {
		var captured:Array<Type> = [];
		final batches = [];
		Context.onAfterTyping(types -> {
			events.push("typing1");
			batches.push(names([
				for (t in types)
					switch t {
						case TClassDecl(r):
							r.get();
						case TEnumDecl(r):
							r.get();
						case TAbstract(r):
							r.get();
						case TTypeDecl(r):
							r.get();
					}
			]));
		});
		Context.onAfterTyping(_ -> events.push("typing2"));
		Context.onGenerate(types -> {
			events.push("generate");
			put("hooks.afterTyping.types", batches.join("|"));
			captured = types.copy();
			put("hooks.generate.types", names([
				for (t in types)
					switch t {
						case TInst(r, _):
							r.get();
						case TEnum(r, _):
							r.get();
						case TAbstract(r, _):
							r.get();
						case TType(r, _):
							r.get();
						case _:
							continue;
					}
			]));
			phase("generate", captured);
			onExport();
		}, false);
		Context.onAfterGenerate(() -> {
			events.push("after");
			phase("after", captured);
			finish();
		});
	}

	function phase(name:String, types:Array<Type>):Void {
		final prefix = "hooks." + name;
		probe(prefix + ".getType", () -> typeName(Context.getType("Main")));
		for (t in types)
			switch t {
				case TInst(r, _) if (r.get().module == "Main" && r.get().name == "Main"):
					probe(prefix + ".constructor", () -> constructor(r.get()));
					probe(prefix + ".fields", () -> {
						final c = r.get();
						return [for (f in c.fields.get().concat(c.statics.get())) f.name].join(",");
					});
				case _:
			}
	}

	static function constructor(c:ClassType):Null<String> {
		if (c.constructor == null)
			return null;
		final f = c.constructor.get();
		return f.name + ":" + typeName(f.type) + "=" + new GeneratorInputExpr().shape(f.expr());
	}

	static function typeName(t:Type):String {
		return switch t {
			case TLazy(f): typeName(f());
			case TMono(r): r.get() == null ? "?" : typeName(r.get());
			case TInst(r, _): r.get().name;
			case TAbstract(r, _): r.get().name;
			case TEnum(r, _): r.get().name;
			case TType(r, _): r.get().name;
			case TFun(args, ret): "(" + [for (arg in args) (arg.opt ? "?" : "") + typeName(arg.t)].join(",") + ")->" + typeName(ret);
			case _: t.getName();
		}
	}

	/** Query known corpus declarations independently of the callback type lists. */
	public function inspect(get:String->Type):Void {
		for (name in ["Main", "Base", "Parcel", "Weight", "Tint"])
			probe(name + ".type", () -> {
				final t = get(name == "Main" ? name : "Main." + name);
				switch t {
					case TInst(ref, _): inspectClass(ref.get());
					case TAbstract(ref, _):
						final a = ref.get();
						put(name + ".impl", a.impl == null ? null : a.impl.get().name);
						put(name + ".enum", Std.string(a.meta.has(":enum")));
						put(name + ".binops", [for (b in a.binops) Std.string(b.op) + "=" + b.field.name].join(","));
						put(name + ".unops", [
							for (u in a.unops)
								Std.string(u.op) + (u.postFix ? " post=" : " pre=") + u.field.name
						].join(","));
						put(name + ".from", [for (c in a.from) typeName(c.t)].join(","));
						put(name + ".to", [for (c in a.to) typeName(c.t)].join(","));
					case TEnum(ref, _):
						final e = ref.get();
						put(name + ".constructors", [
							for (id in e.names) {
								final f = e.constructs.get(id);
								f.name + "#" + f.index + ":" + typeName(f.type);
							}
						].join(","));
					case _:
				}
				return t.getName() + ":" + typeName(t);
			});
		final left = locals.get("lift");
		final right = locals.get("lower");
		if (left != null && right != null && left.length > 0 && right.length > 0) {
			final collisions = [
				for (id in left)
					if (right.contains(id)) left.indexOf(id) + "=" + right.indexOf(id)
			];
			put("Main.crossMethodIds", collisions.length == 0 ? "disjoint" : "lift=lower " + collisions.join(","));
		}
	}

	function inspectClass(c:ClassType):Void {
		final name = c.name;
		put(name + ".isAbstract", Std.string(c.isAbstract));
		put(name + ".isFinal", Std.string(c.isFinal));
		probe(name + ".constructor", () -> constructor(c));
		probe(name + ".init", () -> new GeneratorInputExpr().shape(c.init));
		put(name + ".overrides", [for (f in c.overrides) f.get().name].join(","));
		if (name == "Main")
			probe(name + ".metaMutation", () -> mutate(c.meta, c.pos));
		for (f in c.fields.get())
			field(name + ".instance.", f);
		for (f in c.statics.get())
			field(name + ".static.", f);
	}

	static function mutate(meta:MetaAccess, pos:haxe.macro.Expr.Position):String {
		final tag = ":generatorProbe";
		final before = meta.has(tag);
		meta.add(tag, [], pos);
		final count = meta.extract(tag).length;
		meta.remove(tag);
		return before + "/" + count + "/" + meta.has(tag);
	}

	function field(prefix:String, f:ClassField):Void {
		final key = prefix + f.name;
		put(key, (f.isPublic ? "public " : "private ") + Std.string(f.kind) + ":" + typeName(f.type) + (f.isFinal ? " final" : ""));
		if (f.kind.match(FVar(_, _))) {
			final printer = new haxe.macro.Printer();
			put(key + ".metadata", [
				for (m in f.meta.get())
					m.name + "(" + [for (p in m.params) printer.printExpr(p)].join(",") + ")"
			].join(","));
		}
		if (f.name == "count")
			probe(key + ".metaMutation", () -> mutate(f.meta, f.pos));
		probe(key + ".expr", () -> {
			final expr = new GeneratorInputExpr();
			final value = expr.shape(f.expr());
			locals.set(f.name, expr.declarations);
			return value;
		});
	}
}
