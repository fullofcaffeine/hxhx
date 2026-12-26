import haxe.macro.Type;
import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroTypeHandles;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;

/**
	End-to-end verification of `haxe.macro.TypeTools.applyTypeParameters` in
	`packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx` (`haxe_ocaml-vg9v1`).

	What it proves
	1. Live upstream Haxe 4.3.7 parity: runs the exact same substitution matrix against stock
	   Haxe 4.3.7 (`haxe.macro.TypeTools.applyTypeParameters`) and compares every line against
	   `macro_plugin_std/haxe/macro/TypeTools.hx` under `--interp`.
	2. Stage3 OCaml native compilation + execution: compiles `Stage3ApplyProbe` against the real
	   `packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx` and `haxe.macro.Type` through
	   `Stage3Compiler` + `dune build`, executes the native OCaml binary, and checks that its
	   stdout matches the `--interp` run across every `Type` variant (proving `case TLazy(_):`,
	   `KTypeParameter` physical + owner matching, `TAnonymous` ref creation and unchanged-ref
	   preservation, `TMono` unwrapping, `TEnum`/`TType`/`TAbstract`/`TFun`/`TDynamic`, and arity
	   mismatch errors all compile and run natively).
	3. Compiler-to-plugin wire identity: verifies that `MacroTypeServices` + `MacroTypeWire`
	   preserve distinct `KTypeParameter` owner `pack`s for `First<T>` vs `Second<T>` and
	   `PrivGen<T>`.
**/
class M14MacroTypeToolsApplyTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_macro_type_tools_apply_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root);
		try {
			final upstreamOut = runUpstreamOracle(root);
			final interpOut = runPluginStdInterp(root);
			compareOutput("macro_plugin_std --interp", interpOut, upstreamOut);

			final stage3Dir = writeStage3ApplyProbe(root);
			final stage3InterpOut = runStage3ProbeInterp(root, stage3Dir);
			runWireEndToEndTest(root);
			final stage3NativeOut = runStage3ProbeNative(root, stage3Dir);
			compareOutput("Stage3ApplyProbe OCaml native", stage3NativeOut, stage3InterpOut);
		} catch (error:Dynamic) {
			deleteRecursive(root);
			throw error;
		}
		deleteRecursive(root);
		Sys.println("M14_MACRO_TYPE_TOOLS_APPLY:PASS");
	}

	/** Run the substitution matrix against live upstream Haxe 4.3.7's stock `TypeTools`. */
	static function runUpstreamOracle(root:String):String {
		final dir = root + "/oracle";
		FileSystem.createDirectory(dir + "/p");
		File.saveContent(dir + "/p/Mod.hx", [
			"package p;",
			"class First<T> { public var x:T; }",
			"class Second<T> { public var x:T; }",
			"enum Color { Red; Green; }",
			"enum MyOpt<T> { Some(v:T); None; }",
			"typedef Pair<A, B> = { var first:A; var second:B; }",
			"typedef MyNull<T> = Null<T>;",
			"typedef Box<T> = { var value:T; var items:Array<T>; }",
			"typedef ShadowBox<T> = { var value:T; function shadow<T>(x:T):T; }",
			"abstract Wrap<T>(T) { public inline function new(v:T) this = v; }",
			"@:notNull abstract StrictWrap<T>(T) { public inline function new(v:T) this = v; }",
			"class Mod {}"
		].join("\n"));
		File.saveContent(dir + "/OracleMacro.hx", [
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Type;",
			"import haxe.macro.TypeTools;",
			"class OracleMacro {",
			"#if macro",
			"\tstatic function render(t:Type):String {",
			"\t\treturn switch t {",
			"\t\t\tcase TMono(tm):",
			"\t\t\t\tfinal inner = tm.get();",
			"\t\t\t\tinner == null ? \"TMono(null)\" : \"TMono(\" + render(inner) + \")\";",
			"\t\t\tcase TInst(c, params):",
			"\t\t\t\tfinal cls = c.get();",
			"\t\t\t\tfinal head = cls.pack.length == 0 ? cls.name : cls.pack.join(\".\") + \".\" + cls.name;",
			"\t\t\t\tparams.length == 0 ? head : head + \"<\" + [for (p in params) render(p)].join(\", \") + \">\";",
			"\t\t\tcase TEnum(e, params):",
			"\t\t\t\tfinal en = e.get();",
			"\t\t\t\tfinal head = \"TEnum:\" + (en.pack.length == 0 ? en.name : en.pack.join(\".\") + \".\" + en.name);",
			"\t\t\t\tparams.length == 0 ? head : head + \"<\" + [for (p in params) render(p)].join(\", \") + \">\";",
			"\t\t\tcase TType(td, params):",
			"\t\t\t\tfinal d = td.get();",
			"\t\t\t\tfinal head = \"TType:\" + (d.pack.length == 0 ? d.name : d.pack.join(\".\") + \".\" + d.name);",
			"\t\t\t\tparams.length == 0 ? head : head + \"<\" + [for (p in params) render(p)].join(\", \") + \">\";",
			"\t\t\tcase TAbstract(a, params):",
			"\t\t\t\tfinal ab = a.get();",
			"\t\t\t\tfinal head = \"TAbstract:\" + (ab.pack.length == 0 ? ab.name : ab.pack.join(\".\") + \".\" + ab.name);",
			"\t\t\t\tparams.length == 0 ? head : head + \"<\" + [for (p in params) render(p)].join(\", \") + \">\";",
			"\t\t\tcase TFun(args, ret):",
			"\t\t\t\t\"TFun(\" + [for (a in args) (a.opt ? \"?\" : \"\") + a.name + \":\" + render(a.t)].join(\", \") + \")->\" + render(ret);",
			"\t\t\tcase TAnonymous(a):",
			"\t\t\t\tfinal parts = [for (f in a.get().fields) f.name + \":\" + render(f.type)];",
			"\t\t\t\tparts.sort((x, y) -> x < y ? -1 : x > y ? 1 : 0);",
			"\t\t\t\t\"TAnonymous[\" + parts.join(\", \") + \"]\";",
			"\t\t\tcase TDynamic(inner):",
			"\t\t\t\tinner == null ? \"Dynamic\" : \"Dynamic<\" + render(inner) + \">\";",
			"\t\t\tcase TLazy(_): \"TLazy\";",
			"\t\t};",
			"\t}",
			"\tstatic function isNullable(t:Type):Bool {",
			"\t\treturn switch t {",
			"\t\t\tcase TMono(null): false;",
			"\t\t\tcase TMono(tm): isNullable(tm.get());",
			"\t\t\tcase TAbstract(_.get() => {pack: [], name: \"Null\"}, _): true;",
			"\t\t\tcase TLazy(f): isNullable(f());",
			"\t\t\tcase TType(_.get() => td, tl): isNullable(TypeTools.applyTypeParameters(td.type, td.params, tl));",
			"\t\t\tcase TFun(_): false;",
			"\t\t\tcase TAbstract(_.get() => a, _) if (a.meta.has(\":coreType\")): !a.meta.has(\":notNull\");",
			"\t\t\tcase TAbstract(_.get() => a, tl): !a.meta.has(\":notNull\") && isNullable(TypeTools.applyTypeParameters(a.type, a.params, tl));",
			"\t\t\tcase _: true;",
			"\t\t};",
			"\t}",
			"\tstatic function err(run:() -> Void):String {",
			"\t\ttry { run(); return \"NO_ERROR\"; } catch (e:Dynamic) { return Std.string(e); }",
			"\t}",
			"#end",
			"\tpublic static macro function run():Expr {",
			"\t\tfinal tInt = Context.getType(\"Int\");",
			"\t\tfinal tStr = Context.getType(\"String\");",
			"\t\tfinal tBool = Context.getType(\"Bool\");",
			"\t\tfinal firstParams = switch Context.getType(\"p.Mod.First\") { case TInst(c, _): c.get().params; case _: throw 0; };",
			"\t\tfinal secondParams = switch Context.getType(\"p.Mod.Second\") { case TInst(c, _): c.get().params; case _: throw 0; };",
			"\t\tfinal arrRef = switch Context.getType(\"Array\") { case TInst(c, _): c; case _: throw 0; };",
			"\t\tfinal mapRef = switch Context.getType(\"haxe.ds.StringMap\") { case TInst(c, _): c; case _: throw 0; };",
			"\t\tfinal pairRef = switch Context.getType(\"p.Mod.Pair\") { case TType(d, _): d; case _: throw 0; };",
			"\t\tfinal pairDef = pairRef.get();",
			"\t\tfinal myNullDef = switch Context.getType(\"p.Mod.MyNull\") { case TType(d, _): d.get(); case _: throw 0; };",
			"\t\tfinal boxDef = switch Context.getType(\"p.Mod.Box\") { case TType(d, _): d.get(); case _: throw 0; };",
			"\t\tfinal shadowDef = switch Context.getType(\"p.Mod.ShadowBox\") { case TType(d, _): d.get(); case _: throw 0; };",
			"\t\tfinal optRef = switch Context.getType(\"p.Mod.MyOpt\") { case TEnum(e, _): e; case _: throw 0; };",
			"\t\tfinal colorRef = switch Context.getType(\"p.Mod.Color\") { case TEnum(e, _): e; case _: throw 0; };",
			"\t\tfinal wrapRef = switch Context.getType(\"p.Mod.Wrap\") { case TAbstract(a, _): a; case _: throw 0; };",
			"\t\tfinal wrapDef = wrapRef.get();",
			"\t\tfinal nullRef = switch Context.getType(\"Null\") { case TAbstract(a, _): a; case _: throw 0; };",
			"\t\tfinal out = new Array<String>();",
			"\t\tout.push(\"arity_1_0=\" + err(() -> TypeTools.applyTypeParameters(firstParams[0].t, firstParams, [])));",
			"\t\tout.push(\"arity_0_1=\" + err(() -> TypeTools.applyTypeParameters(tStr, [], [tInt])));",
			"\t\tout.push(\"arity_2_1=\" + err(() -> TypeTools.applyTypeParameters(pairDef.type, pairDef.params, [tInt])));",
			"\t\tout.push(\"empty=\" + render(TypeTools.applyTypeParameters(tStr, [], [])));",
			"\t\tout.push(\"direct=\" + render(TypeTools.applyTypeParameters(firstParams[0].t, firstParams, [tInt])));",
			"\t\tout.push(\"cross_owner=\" + render(TypeTools.applyTypeParameters(secondParams[0].t, firstParams, [tInt])));",
			"\t\tout.push(\"non_tparam=\" + render(TypeTools.applyTypeParameters(tStr, firstParams, [tInt])));",
			"\t\tout.push(\"class_params=\" + render(TypeTools.applyTypeParameters(TInst(arrRef, [firstParams[0].t]), firstParams, [tStr])));",
			"\t\tout.push(\"nested_class=\" + render(TypeTools.applyTypeParameters(TInst(mapRef, [TInst(arrRef, [pairDef.params[1].t])]), pairDef.params, [tInt, tStr])));",
			"\t\tout.push(\"swap=\" + render(TypeTools.applyTypeParameters(TType(pairRef, [pairDef.params[0].t, pairDef.params[1].t]), pairDef.params, [pairDef.params[1].t, tInt])));",
			"\t\tout.push(\"typedef_preserved=\" + render(TypeTools.applyTypeParameters(TType(pairRef, [firstParams[0].t, tStr]), firstParams, [tBool])));",
			"\t\tout.push(\"typedef_body=\" + render(TypeTools.applyTypeParameters(myNullDef.type, myNullDef.params, [tInt])));",
			"\t\tout.push(\"abstract_preserved=\" + render(TypeTools.applyTypeParameters(TAbstract(wrapRef, [firstParams[0].t]), firstParams, [tInt])));",
			"\t\tout.push(\"abstract_body_int=\" + render(TypeTools.applyTypeParameters(wrapDef.type, wrapDef.params, [tInt])));",
			"\t\tout.push(\"abstract_body_null=\" + render(TypeTools.applyTypeParameters(wrapDef.type, wrapDef.params, [TAbstract(nullRef, [tInt])])));",
			"\t\tout.push(\"enum_params=\" + render(TypeTools.applyTypeParameters(TEnum(optRef, [firstParams[0].t]), firstParams, [tBool])));",
			"\t\tout.push(\"enum_empty=\" + render(TypeTools.applyTypeParameters(TEnum(colorRef, []), firstParams, [tBool])));",
			"\t\tfinal fnT = TFun([{name: \"a\", opt: false, t: firstParams[0].t}, {name: \"b\", opt: true, t: TDynamic(firstParams[0].t)}], TInst(arrRef, [firstParams[0].t]));",
			"\t\tout.push(\"fun=\" + render(TypeTools.applyTypeParameters(fnT, firstParams, [tStr])));",
			"\t\tout.push(\"anon_box=\" + render(TypeTools.applyTypeParameters(boxDef.type, boxDef.params, [tStr])));",
			"\t\tout.push(\"anon_shadow=\" + render(TypeTools.applyTypeParameters(shadowDef.type, shadowDef.params, [tStr])));",
			"\t\tout.push(\"dyn_null=\" + render(TypeTools.applyTypeParameters(TDynamic(null), firstParams, [tInt])));",
			"\t\tout.push(\"dyn_inner=\" + render(TypeTools.applyTypeParameters(TDynamic(firstParams[0].t), firstParams, [tInt])));",
			"\t\tfinal mUnbound = switch Context.typeof(macro []) { case TInst(_, [el]): el; case _: throw 0; };",
			"\t\tout.push(\"mono_unbound=\" + render(TypeTools.applyTypeParameters(mUnbound, firstParams, [tInt])));",
			"\t\tfinal mBoundTp = switch Context.typeof(macro []) { case TInst(_, [el]): Context.unify(el, firstParams[0].t); el; case _: throw 0; };",
			"\t\tout.push(\"mono_bound_tp=\" + render(TypeTools.applyTypeParameters(mBoundTp, firstParams, [tInt])));",
			"\t\tfinal mBoundInt = switch Context.typeof(macro []) { case TInst(_, [el]): Context.unify(el, tInt); el; case _: throw 0; };",
			"\t\tout.push(\"mono_bound_int=\" + render(TypeTools.applyTypeParameters(mBoundInt, firstParams, [tStr])));",
			"\t\tfinal mBoundArr = switch Context.typeof(macro []) { case TInst(_, [el]): Context.unify(el, TInst(arrRef, [firstParams[0].t])); el; case _: throw 0; };",
			"\t\tout.push(\"mono_bound_arr=\" + render(TypeTools.applyTypeParameters(mBoundArr, firstParams, [tStr])));",
			"\t\tfinal nullChecks = [",
			"\t\t\t\"Int=\" + isNullable(tInt),",
			"\t\t\t\"String=\" + isNullable(tStr),",
			"\t\t\t\"Null<Int>=\" + isNullable(TAbstract(nullRef, [tInt])),",
			"\t\t\t\"MyNull<Int>=\" + isNullable(Context.typeof(macro (null : p.Mod.MyNull<Int>))),",
			"\t\t\t\"Wrap<Int>=\" + isNullable(Context.typeof(macro (null : p.Mod.Wrap<Int>))),",
			"\t\t\t\"Wrap<String>=\" + isNullable(Context.typeof(macro (null : p.Mod.Wrap<String>))),",
			"\t\t\t\"Wrap<Null<Int>>=\" + isNullable(Context.typeof(macro (null : p.Mod.Wrap<Null<Int>>))),",
			"\t\t\t\"StrictWrap<String>=\" + isNullable(Context.typeof(macro (null : p.Mod.StrictWrap<String>)))",
			"\t\t];",
			"\t\tout.push(\"isNullable=\" + nullChecks.join(\",\"));",
			"\t\tfinal text = out.join(\"\\n\");",
			"\t\treturn macro Sys.println($v{text});",
			"\t}",
			"}"
		].join("\n"));
		File.saveContent(dir + "/OracleMain.hx", "class OracleMain { static function main() OracleMacro.run(); }\n");
		return run("haxe", ["-cp", dir, "-main", "OracleMain", "--interp"]);
	}

	/** Write the self-contained probe targeting `packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx`. */
	static function writePluginStdProbe(root:String):String {
		final dir = root + "/probe";
		FileSystem.createDirectory(dir);
		File.saveContent(dir + "/PluginStdProbe.hx", [
			"import haxe.macro.Expr;",
			"import haxe.macro.Type;",
			"import haxe.macro.TypeTools;",
			"class PluginStdProbe {",
			"\tstatic function pos():Position {",
			"\t\tfinal p:Position = {file: \"probe.hx\", min: 0, max: 0};",
			"\t\treturn p;",
			"\t}",
			"\tstatic function noExpr():Null<TypedExpr> return null;",
			"\tstatic function meta(names:Array<String>):MetaAccess {",
			"\t\tfinal entries:Metadata = [];",
			"\t\tfor (n in names)",
			"\t\t\tentries.push({name: n, params: [], pos: pos()});",
			"\t\tfinal access:MetaAccess = {",
			"\t\t\tget: () -> entries.copy(),",
			"\t\t\textract: name -> extractMeta(entries, name),",
			"\t\t\tadd: (name, params, p) -> throw \"unused\",",
			"\t\t\tremove: name -> throw \"unused\",",
			"\t\t\thas: name -> hasMeta(entries, name)",
			"\t\t};",
			"\t\treturn access;",
			"\t}",
			"\tstatic function extractMeta(entries:Metadata, name:String):Array<MetadataEntry> {",
			"\t\tfinal out:Array<MetadataEntry> = [];",
			"\t\tfor (e in entries)",
			"\t\t\tif (e.name == name)",
			"\t\t\t\tout.push(e);",
			"\t\treturn out;",
			"\t}",
			"\tstatic function hasMeta(entries:Metadata, name:String):Bool {",
			"\t\tfor (e in entries)",
			"\t\t\tif (e.name == name)",
			"\t\t\t\treturn true;",
			"\t\treturn false;",
			"\t}",
			"\tstatic function emptyFields():Ref<Array<ClassField>> {",
			"\t\tfinal empty:Array<ClassField> = [];",
			"\t\tfinal r:Ref<Array<ClassField>> = {get: () -> empty, toString: () -> \"fields\"};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function makeClass(pack:Array<String>, name:String, module:String, kind:ClassKind, params:Array<TypeParameter>):Ref<ClassType> {",
			"\t\tfinal cls:ClassType = {",
			"\t\t\tpack: pack,",
			"\t\t\tname: name,",
			"\t\t\tmodule: module,",
			"\t\t\tpos: pos(),",
			"\t\t\tisPrivate: false,",
			"\t\t\tisExtern: false,",
			"\t\t\tparams: params,",
			"\t\t\tmeta: meta([]),",
			"\t\t\tdoc: null,",
			"\t\t\texclude: () -> {},",
			"\t\t\tkind: kind,",
			"\t\t\tisInterface: false,",
			"\t\t\tisFinal: false,",
			"\t\t\tisAbstract: false,",
			"\t\t\tsuperClass: null,",
			"\t\t\tinterfaces: [],",
			"\t\t\tfields: emptyFields(),",
			"\t\t\tstatics: emptyFields(),",
			"\t\t\tconstructor: null,",
			"\t\t\tinit: null,",
			"\t\t\toverrides: []",
			"\t\t};",
			"\t\tfinal label = pack.length == 0 ? name : pack.join(\".\") + \".\" + name;",
			"\t\tfinal r:Ref<ClassType> = {get: () -> cls, toString: () -> label};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function makeTpRef(pack:Array<String>, name:String, module:String):Ref<ClassType> {",
			"\t\tfinal constraints:Array<Type> = [];",
			"\t\treturn makeClass(pack, name, module, KTypeParameter(constraints), []);",
			"\t}",
			"\tstatic function makeTp(pack:Array<String>, name:String, module:String):TypeParameter {",
			"\t\tfinal ref = makeTpRef(pack, name, module);",
			"\t\tfinal tp:TypeParameter = {name: name, t: TInst(ref, []), defaultType: null};",
			"\t\treturn tp;",
			"\t}",
			"\tstatic function makeEnum(pack:Array<String>, name:String, module:String, params:Array<TypeParameter>):Ref<EnumType> {",
			"\t\tfinal label = pack.length == 0 ? name : pack.join(\".\") + \".\" + name;",
			"\t\tfinal r:Ref<EnumType> = {get: () -> throw \"unused\", toString: () -> label};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function makeDef(pack:Array<String>, name:String, module:String, params:Array<TypeParameter>, body:Type):Ref<DefType> {",
			"\t\tfinal def:DefType = {",
			"\t\t\tpack: pack,",
			"\t\t\tname: name,",
			"\t\t\tmodule: module,",
			"\t\t\tpos: pos(),",
			"\t\t\tisPrivate: false,",
			"\t\t\tisExtern: false,",
			"\t\t\tparams: params,",
			"\t\t\tmeta: meta([]),",
			"\t\t\tdoc: null,",
			"\t\t\texclude: () -> {},",
			"\t\t\ttype: body",
			"\t\t};",
			"\t\tfinal label = pack.length == 0 ? name : pack.join(\".\") + \".\" + name;",
			"\t\tfinal r:Ref<DefType> = {get: () -> def, toString: () -> label};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function makeAbstract(pack:Array<String>, name:String, module:String, params:Array<TypeParameter>, body:Type, metaNames:Array<String>):Ref<AbstractType> {",
			"\t\tfinal binops:Array<{op:Binop, field:ClassField}> = [];",
			"\t\tfinal unops:Array<{op:Unop, postFix:Bool, field:ClassField}> = [];",
			"\t\tfinal casts:Array<{t:Type, field:Null<ClassField>}> = [];",
			"\t\tfinal arr:Array<ClassField> = [];",
			"\t\tfinal ab:AbstractType = {",
			"\t\t\tpack: pack,",
			"\t\t\tname: name,",
			"\t\t\tmodule: module,",
			"\t\t\tpos: pos(),",
			"\t\t\tisPrivate: false,",
			"\t\t\tisExtern: false,",
			"\t\t\tparams: params,",
			"\t\t\tmeta: meta(metaNames),",
			"\t\t\tdoc: null,",
			"\t\t\texclude: () -> {},",
			"\t\t\ttype: body,",
			"\t\t\timpl: null,",
			"\t\t\tbinops: binops,",
			"\t\t\tunops: unops,",
			"\t\t\tfrom: casts,",
			"\t\t\tto: casts,",
			"\t\t\tarray: arr,",
			"\t\t\tresolve: null,",
			"\t\t\tresolveWrite: null",
			"\t\t};",
			"\t\tfinal label = pack.length == 0 ? name : pack.join(\".\") + \".\" + name;",
			"\t\tfinal r:Ref<AbstractType> = {get: () -> ab, toString: () -> label};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function makeField(name:String, type:Type, kind:FieldKind, params:Array<TypeParameter>):ClassField {",
			"\t\tfinal cf:ClassField = {",
			"\t\t\tname: name,",
			"\t\t\ttype: type,",
			"\t\t\tisPublic: true,",
			"\t\t\tisExtern: false,",
			"\t\t\tisFinal: false,",
			"\t\t\tisAbstract: false,",
			"\t\t\tparams: params,",
			"\t\t\tmeta: meta([]),",
			"\t\t\tkind: kind,",
			"\t\t\texpr: noExpr,",
			"\t\t\tpos: pos(),",
			"\t\t\tdoc: null,",
			"\t\t\toverloads: emptyFields()",
			"\t\t};",
			"\t\treturn cf;",
			"\t}",
			"\tstatic function makeAnon(fields:Array<ClassField>):Ref<AnonType> {",
			"\t\tfinal anon:AnonType = {fields: fields, status: AClosed};",
			"\t\tfinal r:Ref<AnonType> = {get: () -> anon, toString: () -> \"<anonymous>\"};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function makeMono(bound:Null<Type>):Ref<Null<Type>> {",
			"\t\tfinal holder = new MonoHolder(bound);",
			"\t\tfinal r:Ref<Null<Type>> = {get: holder.get, toString: () -> \"<mono>\"};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function render(t:Type):String {",
			"\t\tswitch t {",
			"\t\t\tcase TMono(tm):",
			"\t\t\t\tfinal inner:Null<Type> = tm.get();",
			"\t\t\t\treturn inner == null ? \"TMono(null)\" : \"TMono(\" + render(inner) + \")\";",
			"\t\t\tcase TInst(c, params):",
			"\t\t\t\tfinal cls = c.get();",
			"\t\t\t\tfinal head = cls.pack.length == 0 ? cls.name : cls.pack.join(\".\") + \".\" + cls.name;",
			"\t\t\t\treturn params.length == 0 ? head : head + \"<\" + renderList(params) + \">\";",
			"\t\t\tcase TEnum(e, params):",
			"\t\t\t\tfinal head = \"TEnum:\" + e.toString();",
			"\t\t\t\treturn params.length == 0 ? head : head + \"<\" + renderList(params) + \">\";",
			"\t\t\tcase TType(td, params):",
			"\t\t\t\tfinal d = td.get();",
			"\t\t\t\tfinal head = \"TType:\" + (d.pack.length == 0 ? d.name : d.pack.join(\".\") + \".\" + d.name);",
			"\t\t\t\treturn params.length == 0 ? head : head + \"<\" + renderList(params) + \">\";",
			"\t\t\tcase TAbstract(a, params):",
			"\t\t\t\tfinal ab = a.get();",
			"\t\t\t\tfinal head = \"TAbstract:\" + (ab.pack.length == 0 ? ab.name : ab.pack.join(\".\") + \".\" + ab.name);",
			"\t\t\t\treturn params.length == 0 ? head : head + \"<\" + renderList(params) + \">\";",
			"\t\t\tcase TFun(args, ret):",
			"\t\t\t\tfinal parts:Array<String> = [];",
			"\t\t\t\tfor (a in args)",
			"\t\t\t\t\tparts.push((a.opt ? \"?\" : \"\") + a.name + \":\" + render(a.t));",
			"\t\t\t\treturn \"TFun(\" + parts.join(\", \") + \")->\" + render(ret);",
			"\t\t\tcase TAnonymous(a):",
			"\t\t\t\tfinal parts:Array<String> = [];",
			"\t\t\t\tfor (f in a.get().fields)",
			"\t\t\t\t\tparts.push(f.name + \":\" + render(f.type));",
			"\t\t\t\tparts.sort((x, y) -> x < y ? -1 : x > y ? 1 : 0);",
			"\t\t\t\treturn \"TAnonymous[\" + parts.join(\", \") + \"]\";",
			"\t\t\tcase TDynamic(inner):",
			"\t\t\t\treturn inner == null ? \"Dynamic\" : \"Dynamic<\" + render(inner) + \">\";",
			"\t\t\tcase TLazy(_):",
			"\t\t\t\treturn \"TLazy\";",
			"\t\t}",
			"\t}",
			"\tstatic function renderList(items:Array<Type>):String {",
			"\t\tfinal parts:Array<String> = [];",
			"\t\tfor (item in items)",
			"\t\t\tparts.push(render(item));",
			"\t\treturn parts.join(\", \");",
			"\t}",
			"\tstatic function isNullable(t:Type):Bool {",
			"\t\tswitch t {",
			"\t\t\tcase TMono(tm):",
			"\t\t\t\tif (tm == null)",
			"\t\t\t\t\treturn false;",
			"\t\t\t\tfinal bound:Null<Type> = tm.get();",
			"\t\t\t\treturn bound == null ? true : isNullable(bound);",
			"\t\t\tcase TAbstract(aRef, tl):",
			"\t\t\t\tfinal a = aRef.get();",
			"\t\t\t\tif (a.pack.length == 0 && a.name == \"Null\")",
			"\t\t\t\t\treturn true;",
			"\t\t\t\tif (a.meta.has(\":coreType\"))",
			"\t\t\t\t\treturn !a.meta.has(\":notNull\");",
			"\t\t\t\treturn !a.meta.has(\":notNull\") && isNullable(TypeTools.applyTypeParameters(a.type, a.params, tl));",
			"\t\t\tcase TLazy(_):",
			"\t\t\t\treturn false;",
			"\t\t\tcase TType(tdRef, tl):",
			"\t\t\t\tfinal td = tdRef.get();",
			"\t\t\t\treturn isNullable(TypeTools.applyTypeParameters(td.type, td.params, tl));",
			"\t\t\tcase TFun(_, _):",
			"\t\t\t\treturn false;",
			"\t\t\tcase _:",
			"\t\t\t\treturn true;",
			"\t\t}",
			"\t}",
			"\tstatic function arityError(t:Type, ps:Array<TypeParameter>, cs:Array<Type>):String {",
			"\t\ttry {",
			"\t\t\tTypeTools.applyTypeParameters(t, ps, cs);",
			"\t\t\treturn \"NO_ERROR\";",
			"\t\t} catch (e:String) {",
			"\t\t\treturn e;",
			"\t\t}",
			"\t}",
			"\tstatic function runArityAndInst(out:Array<String>, tInt:Type, tStr:Type, arrRef:Ref<ClassType>, mapRef:Ref<ClassType>, firstTp:TypeParameter, secondTp:TypeParameter, pairParams:Array<TypeParameter>, pairRef:Ref<DefType>):Void {",
			"\t\tfinal firstParams = [firstTp];",
			"\t\tfinal freshFirst = TInst(makeTpRef([\"p\", \"First\"], \"T\", \"p.Mod\"), []);",
			"\t\tif (render(TypeTools.applyTypeParameters(freshFirst, firstParams, [tInt])) != \"TAbstract:Int\")",
			"\t\t\tthrow \"fresh Ref wrapper for same owner did not substitute\";",
			"\t\tout.push(\"arity_1_0=\" + arityError(firstTp.t, firstParams, []));",
			"\t\tout.push(\"arity_0_1=\" + arityError(tStr, [], [tInt]));",
			"\t\tout.push(\"arity_2_1=\" + arityError(pairRef.get().type, pairParams, [tInt]));",
			"\t\tout.push(\"empty=\" + render(TypeTools.applyTypeParameters(tStr, [], [])));",
			"\t\tout.push(\"direct=\" + render(TypeTools.applyTypeParameters(firstTp.t, firstParams, [tInt])));",
			"\t\tout.push(\"cross_owner=\" + render(TypeTools.applyTypeParameters(secondTp.t, firstParams, [tInt])));",
			"\t\tout.push(\"non_tparam=\" + render(TypeTools.applyTypeParameters(tStr, firstParams, [tInt])));",
			"\t\tout.push(\"class_params=\" + render(TypeTools.applyTypeParameters(TInst(arrRef, [firstTp.t]), firstParams, [tStr])));",
			"\t\tout.push(\"nested_class=\" + render(TypeTools.applyTypeParameters(TInst(mapRef, [TInst(arrRef, [pairParams[1].t])]), pairParams, [tInt, tStr])));",
			"\t\tout.push(\"swap=\" + render(TypeTools.applyTypeParameters(TType(pairRef, [pairParams[0].t, pairParams[1].t]), pairParams, [pairParams[1].t, tInt])));",
			"\t}",
			"\tstatic function runDefAbsEnum(out:Array<String>, tInt:Type, tStr:Type, tBool:Type, nullRef:Ref<AbstractType>, firstTp:TypeParameter, pairRef:Ref<DefType>, myNullRef:Ref<DefType>, wrapRef:Ref<AbstractType>):Void {",
			"\t\tfinal firstParams = [firstTp];",
			"\t\tfinal wrapDef = wrapRef.get();",
			"\t\tfinal optTp = makeTp([\"p\", \"MyOpt\"], \"T\", \"p.Mod\");",
			"\t\tfinal optRef = makeEnum([\"p\"], \"MyOpt\", \"p.Mod\", [optTp]);",
			"\t\tfinal colorRef = makeEnum([\"p\"], \"Color\", \"p.Mod\", []);",
			"\t\tout.push(\"typedef_preserved=\" + render(TypeTools.applyTypeParameters(TType(pairRef, [firstTp.t, tStr]), firstParams, [tBool])));",
			"\t\tout.push(\"typedef_body=\" + render(TypeTools.applyTypeParameters(myNullRef.get().type, myNullRef.get().params, [tInt])));",
			"\t\tout.push(\"abstract_preserved=\" + render(TypeTools.applyTypeParameters(TAbstract(wrapRef, [firstTp.t]), firstParams, [tInt])));",
			"\t\tout.push(\"abstract_body_int=\" + render(TypeTools.applyTypeParameters(wrapDef.type, wrapDef.params, [tInt])));",
			"\t\tout.push(\"abstract_body_null=\" + render(TypeTools.applyTypeParameters(wrapDef.type, wrapDef.params, [TAbstract(nullRef, [tInt])])));",
			"\t\tout.push(\"enum_params=\" + render(TypeTools.applyTypeParameters(TEnum(optRef, [firstTp.t]), firstParams, [tBool])));",
			"\t\tout.push(\"enum_empty=\" + render(TypeTools.applyTypeParameters(TEnum(colorRef, []), firstParams, [tBool])));",
			"\t}",
			"\tstatic function runFunAnonDynMono(out:Array<String>, tInt:Type, tStr:Type, arrRef:Ref<ClassType>, firstTp:TypeParameter):Void {",
			"\t\tfinal firstParams = [firstTp];",
			"\t\tfinal plainAnonRef = makeAnon([makeField(\"n\", tInt, FVar(AccNormal, AccNormal), [])]);",
			"\t\tswitch TypeTools.applyTypeParameters(TAnonymous(plainAnonRef), firstParams, [tStr]) {",
			"\t\t\tcase TAnonymous(keptRef):",
			"\t\t\t\tif (keptRef != plainAnonRef) throw \"unchanged TAnonymous must retain its original Ref\";",
			"\t\t\tcase _: throw \"expected TAnonymous\";",
			"\t\t}",
			"\t\tfinal fnArgs:Array<{name:String, opt:Bool, t:Type}> = [{name: \"a\", opt: false, t: firstTp.t}, {name: \"b\", opt: true, t: TDynamic(firstTp.t)}];",
			"\t\tout.push(\"fun=\" + render(TypeTools.applyTypeParameters(TFun(fnArgs, TInst(arrRef, [firstTp.t])), firstParams, [tStr])));",
			"\t\tfinal boxTp = makeTp([\"p\", \"Box\"], \"T\", \"p.Mod\");",
			"\t\tfinal boxBody = TAnonymous(makeAnon([",
			"\t\t\tmakeField(\"value\", TInst(makeTpRef([\"p\", \"Box\"], \"T\", \"p.Mod\"), []), FVar(AccNormal, AccNormal), []),",
			"\t\t\tmakeField(\"items\", TInst(arrRef, [TInst(makeTpRef([\"p\", \"Box\"], \"T\", \"p.Mod\"), [])]), FVar(AccNormal, AccNormal), [])",
			"\t\t]));",
			"\t\tfinal boxDef = makeDef([\"p\"], \"Box\", \"p.Mod\", [boxTp], boxBody).get();",
			"\t\tout.push(\"anon_box=\" + render(TypeTools.applyTypeParameters(boxDef.type, boxDef.params, [tStr])));",
			"\t\tfinal shadowTp = makeTp([\"p\", \"ShadowBox\"], \"T\", \"p.Mod\");",
			"\t\tfinal shadowMethodTp = makeTp([\"shadow\"], \"T\", \"p.Mod\");",
			"\t\tfinal shadowBody = TAnonymous(makeAnon([",
			"\t\t\tmakeField(\"value\", shadowTp.t, FVar(AccNormal, AccNormal), []),",
			"\t\t\tmakeField(\"shadow\", TFun([{name: \"x\", opt: false, t: shadowMethodTp.t}], shadowMethodTp.t), FMethod(MethNormal), [shadowMethodTp])",
			"\t\t]));",
			"\t\tfinal shadowDef = makeDef([\"p\"], \"ShadowBox\", \"p.Mod\", [shadowTp], shadowBody).get();",
			"\t\tout.push(\"anon_shadow=\" + render(TypeTools.applyTypeParameters(shadowDef.type, shadowDef.params, [tStr])));",
			"\t\tout.push(\"dyn_null=\" + render(TypeTools.applyTypeParameters(TDynamic(null), firstParams, [tInt])));",
			"\t\tout.push(\"dyn_inner=\" + render(TypeTools.applyTypeParameters(TDynamic(firstTp.t), firstParams, [tInt])));",
			"\t\tout.push(\"mono_unbound=\" + render(TypeTools.applyTypeParameters(TMono(makeMono(null)), firstParams, [tInt])));",
			"\t\tout.push(\"mono_bound_tp=\" + render(TypeTools.applyTypeParameters(TMono(makeMono(firstTp.t)), firstParams, [tInt])));",
			"\t\tout.push(\"mono_bound_int=\" + render(TypeTools.applyTypeParameters(TMono(makeMono(tInt)), firstParams, [tStr])));",
			"\t\tout.push(\"mono_bound_arr=\" + render(TypeTools.applyTypeParameters(TMono(makeMono(TInst(arrRef, [firstTp.t]))), firstParams, [tStr])));",
			"\t}",
			"\tstatic function runNullable(out:Array<String>, tInt:Type, tStr:Type, nullRef:Ref<AbstractType>, myNullRef:Ref<DefType>, wrapRef:Ref<AbstractType>):Void {",
			"\t\tfinal strictTp = makeTp([\"p\", \"StrictWrap\"], \"T\", \"p.Mod\");",
			"\t\tfinal strictRef = makeAbstract([\"p\"], \"StrictWrap\", \"p.Mod\", [strictTp], strictTp.t, [\":notNull\"]);",
			"\t\tfinal nullChecks:Array<String> = [",
			"\t\t\t\"Int=\" + isNullable(tInt),",
			"\t\t\t\"String=\" + isNullable(tStr),",
			"\t\t\t\"Null<Int>=\" + isNullable(TAbstract(nullRef, [tInt])),",
			"\t\t\t\"MyNull<Int>=\" + isNullable(TType(myNullRef, [tInt])),",
			"\t\t\t\"Wrap<Int>=\" + isNullable(TAbstract(wrapRef, [tInt])),",
			"\t\t\t\"Wrap<String>=\" + isNullable(TAbstract(wrapRef, [tStr])),",
			"\t\t\t\"Wrap<Null<Int>>=\" + isNullable(TAbstract(wrapRef, [TAbstract(nullRef, [tInt])])),",
			"\t\t\t\"StrictWrap<String>=\" + isNullable(TAbstract(strictRef, [tStr]))",
			"\t\t];",
			"\t\tout.push(\"isNullable=\" + nullChecks.join(\",\"));",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tfinal tInt = TAbstract(makeAbstract([], \"Int\", \"StdTypes\", [], TDynamic(null), [\":coreType\", \":notNull\"]), []);",
			"\t\tfinal tStr = TInst(makeClass([], \"String\", \"String\", KNormal, []), []);",
			"\t\tfinal tBool = TAbstract(makeAbstract([], \"Bool\", \"StdTypes\", [], TDynamic(null), [\":coreType\", \":notNull\"]), []);",
			"\t\tfinal nullTp = makeTp([\"Null\"], \"T\", \"StdTypes\");",
			"\t\tfinal nullRef = makeAbstract([], \"Null\", \"StdTypes\", [nullTp], nullTp.t, [\":coreType\"]);",
			"\t\tfinal arrRef = makeClass([], \"Array\", \"Array\", KNormal, [makeTp([\"Array\"], \"T\", \"Array\")]);",
			"\t\tfinal mapRef = makeClass([\"haxe\", \"ds\"], \"StringMap\", \"haxe.ds.StringMap\", KNormal, [makeTp([\"haxe\", \"ds\", \"StringMap\"], \"T\", \"haxe.ds.StringMap\")]);",
			"\t\tfinal firstTp = makeTp([\"p\", \"First\"], \"T\", \"p.Mod\");",
			"\t\tfinal secondTp = makeTp([\"p\", \"Second\"], \"T\", \"p.Mod\");",
			"\t\tfinal pairA = makeTp([\"p\", \"Pair\"], \"A\", \"p.Mod\");",
			"\t\tfinal pairB = makeTp([\"p\", \"Pair\"], \"B\", \"p.Mod\");",
			"\t\tfinal pairBody = TAnonymous(makeAnon([makeField(\"first\", pairA.t, FVar(AccNormal, AccNormal), []), makeField(\"second\", pairB.t, FVar(AccNormal, AccNormal), [])]));",
			"\t\tfinal pairRef = makeDef([\"p\"], \"Pair\", \"p.Mod\", [pairA, pairB], pairBody);",
			"\t\tfinal myNullRef = makeDef([\"p\"], \"MyNull\", \"p.Mod\", [makeTp([\"p\", \"MyNull\"], \"T\", \"p.Mod\")], TAbstract(nullRef, [TInst(makeTpRef([\"p\", \"MyNull\"], \"T\", \"p.Mod\"), [])]));",
			"\t\tfinal wrapRef = makeAbstract([\"p\"], \"Wrap\", \"p.Mod\", [makeTp([\"p\", \"Wrap\"], \"T\", \"p.Mod\")], TInst(makeTpRef([\"p\", \"Wrap\"], \"T\", \"p.Mod\"), []), []);",
			"\t\tfinal out:Array<String> = [];",
			"\t\trunArityAndInst(out, tInt, tStr, arrRef, mapRef, firstTp, secondTp, [pairA, pairB], pairRef);",
			"\t\trunDefAbsEnum(out, tInt, tStr, tBool, nullRef, firstTp, pairRef, myNullRef, wrapRef);",
			"\t\trunFunAnonDynMono(out, tInt, tStr, arrRef, firstTp);",
			"\t\trunNullable(out, tInt, tStr, nullRef, myNullRef, wrapRef);",
			"\t\tSys.println(out.join(\"\\n\"));",
			"\t}",
			"}",
			"private class MonoHolder {",
			"\tfinal value:Null<Type>;",
			"\tpublic function new(value:Null<Type>) this.value = value;",
			"\tpublic function get():Null<Type> return value;",
			"}"
		].join("\n"));
		return dir;
	}

	/** Run `PluginStdProbe` in Haxe `--interp` with `macro_plugin_std/haxe/macro/TypeTools.hx`. */
	static function runPluginStdInterp(root:String):String {
		final probeDir = writePluginStdProbe(root);
		final stubDir = writeContextStub(root);
		return run("haxe", [
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			stubDir,
			"-cp",
			probeDir,
			"-main",
			"PluginStdProbe",
			"--interp"
		]);
	}

	/**
		Provide a lightweight `haxe.macro.Context` stub with the exact surface `TypeTools.hx`
		references (`types.toString`, `follow`, `toComplexType`), so both `--interp` and the
		in-process Stage3 `--interp` test compile and execute the real
		`packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx` without pulling the full
		`MacroSyntaxWire`/`MacroTypeWire` graph through eval.
	**/
	static function writeContextStub(root:String):String {
		final stubDir = root + "/context_stub";
		FileSystem.createDirectory(stubDir + "/haxe/macro");
		File.saveContent(stubDir + "/haxe/macro/Context.hx", [
			"package haxe.macro;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Type;",
			"class Context {",
			"\t@:allow(haxe.macro.TypeTools)",
			"\tstatic final types = new StubTypePrinter();",
			"\tpublic static function follow(t:Type, ?once:Bool):Type return t;",
			"\tpublic static function followWithAbstracts(t:Type, ?once:Bool):Type return t;",
			"\tpublic static function getPosInfos(p:Position):{file:String, min:Int, max:Int} return {file: \"probe.hx\", min: 0, max: 0};",
			"\tpublic static function unify(t1:Type, t2:Type):Bool return false;",
			"\tpublic static function toComplexType(t:Null<Type>):Null<ComplexType> return null;",
			"}",
			"private class StubTypePrinter {",
			"\tpublic function new() {}",
			"\tpublic function toString(t:Type):String return \"\";",
			"}"
		].join("\n"));
		return stubDir;
	}

	/**
		Write a compact probe covering every `Type` variant, `KTypeParameter` physical + owner
		matching, unchanged `TAnonymous` ref preservation, `TMono` unwrapping, and arity error
		for Stage3 OCaml compilation + `dune build` + native execution.
	**/
	static function writeStage3ApplyProbe(root:String):String {
		final dir = root + "/stage3_probe";
		FileSystem.createDirectory(dir);
		File.saveContent(dir + "/Stage3ApplyProbe.hx", [
			"import haxe.macro.Expr;",
			"import haxe.macro.Type;",
			"import haxe.macro.TypeTools;",
			"class Stage3ApplyProbe {",
			"\tstatic function checkTools(tInt:Type, tStr:Type):Void {",
			"\t\tfinal base = mkClass([], \"Base\", \"Base\", KNormal);",
			"\t\tbase.get().statics.get().push(mkField(\"shared\", tStr));",
			"\t\tfinal owner = mkClass([], \"Host\", \"Host\", KNormal);",
			"\t\towner.get().superClass = {t: base, params: []};",
			"\t\towner.get().fields.get().push(mkField(\"count\", tInt));",
			"\t\tfinal field = TypeTools.findField(owner.get(), \"count\");",
			"\t\tfinal sharedField = TypeTools.findField(owner.get(), \"shared\", true);",
			"\t\tfinal items:Array<String> = [];",
			"\t\tfinal subject = TInst(owner, [field.type]);",
			"\t\tTypeTools.iter(subject, child -> { items.push(show(child)); });",
			"\t\tfinal mapped = TypeTools.map(subject, child -> tStr);",
			"\t\tfinal lazyVal = TLazy(() -> subject);",
			"\t\tfinal lazySame = TypeTools.map(lazyVal, child -> child);",
			"\t\tfinal lazyChanged = TypeTools.map(lazyVal, _ -> tStr);",
			"\t\tfinal dynMapped = TypeTools.map(TDynamic(subject), child -> child);",
			"\t\tfinal staticsAnon:AnonType = {fields: [], status: AClassStatics(owner)};",
			"\t\tfinal staticsRef:Ref<AnonType> = {get: () -> staticsAnon, toString: () -> \"<statics>\"};",
			"\t\tfinal staticsMod = switch TypeTools.toModuleType(TAnonymous(staticsRef)) {",
			"\t\t\tcase TClassDecl(ref): ref.toString();",
			"\t\t\tcase _: throw \"expected class statics\";",
			"\t\t};",
			"\t\tswitch TypeTools.toModuleType(mapped) {",
			"\t\t\tcase TClassDecl(ref): Sys.println(ref.toString() + \"=\" + items.join(\",\") + \":\" + show(mapped) + \":\" + show(sharedField.type) + \":\" + show(lazySame) + \":\" + show(lazyChanged) + \":\" + show(dynMapped) + \":\" + staticsMod);",
			"\t\t\tcase _: throw \"expected class\";",
			"\t\t}",
			"\t}",
			"\tstatic function mkPos():Position {",
			"\t\tfinal p:Position = {file: \"s3.hx\", min: 0, max: 0};",
			"\t\treturn p;",
			"\t}",
			"\tstatic function mkMeta():MetaAccess {",
			"\t\tfinal m:MetaAccess = {get: () -> [], extract: _ -> [], add: (_, _, _) -> {}, remove: _ -> {}, has: _ -> false};",
			"\t\treturn m;",
			"\t}",
			"\tstatic function mkEmptyFields():Ref<Array<ClassField>> {",
			"\t\tfinal emptyF:Array<ClassField> = [];",
			"\t\tfinal r:Ref<Array<ClassField>> = {get: () -> emptyF, toString: () -> \"f\"};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function mkClass(pack:Array<String>, name:String, module:String, kind:ClassKind):Ref<ClassType> {",
			"\t\tfinal cls:ClassType = {",
			"\t\t\tpack: pack, name: name, module: module, pos: mkPos(),",
			"\t\t\tisPrivate: false, isExtern: false, params: [],",
			"\t\t\tmeta: mkMeta(), doc: null, exclude: () -> {}, kind: kind,",
			"\t\t\tisInterface: false, isFinal: false, isAbstract: false,",
			"\t\t\tsuperClass: null, interfaces: [],",
			"\t\t\tfields: mkEmptyFields(), statics: mkEmptyFields(),",
			"\t\t\tconstructor: null, init: null, overrides: []",
			"\t\t};",
			"\t\tfinal label = pack.length == 0 ? name : pack.join(\".\") + \".\" + name;",
			"\t\tfinal r:Ref<ClassType> = {get: () -> cls, toString: () -> label};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function noExpr():Null<TypedExpr> return null;",
			"\tstatic function noDef():DefType throw \"unused\";",
			"\tstatic function noAbs():AbstractType throw \"unused\";",
			"\tstatic function noEnum():EnumType throw \"unused\";",
			"\tstatic function mkField(name:String, type:Type):ClassField {",
			"\t\tfinal cf:ClassField = {",
			"\t\t\tname: name, type: type, isPublic: true, isExtern: false, isFinal: false, isAbstract: false,",
			"\t\t\tparams: [], meta: mkMeta(), kind: FVar(AccNormal, AccNormal),",
			"\t\t\texpr: noExpr, pos: mkPos(), doc: null, overloads: mkEmptyFields()",
			"\t\t};",
			"\t\treturn cf;",
			"\t}",
			"\tstatic function mkDefType(label:String, params:Array<Type>):Type {",
			"\t\tfinal r:Ref<DefType> = {get: noDef, toString: () -> label};",
			"\t\treturn TType(r, params);",
			"\t}",
			"\tstatic function mkAbsType(label:String, params:Array<Type>):Type {",
			"\t\tfinal r:Ref<AbstractType> = {get: noAbs, toString: () -> label};",
			"\t\treturn TAbstract(r, params);",
			"\t}",
			"\tstatic function mkEnumType(label:String, params:Array<Type>):Type {",
			"\t\tfinal r:Ref<EnumType> = {get: noEnum, toString: () -> label};",
			"\t\treturn TEnum(r, params);",
			"\t}",
			"\tstatic function mkAnonRef(field:ClassField, label:String):Ref<AnonType> {",
			"\t\tfinal anon:AnonType = {fields: [field], status: AClosed};",
			"\t\tfinal r:Ref<AnonType> = {get: () -> anon, toString: () -> label};",
			"\t\treturn r;",
			"\t}",
			"\tstatic function mkMonoType(bound:Null<Type>, label:String):Type {",
			"\t\tfinal holder = new Stage3MonoHolder(bound);",
			"\t\tfinal r:Ref<Null<Type>> = {get: holder.get, toString: () -> label};",
			"\t\treturn TMono(r);",
			"\t}",
			"\tstatic function checkArity(t:Type, ps:Array<TypeParameter>):String {",
			"\t\ttry {",
			"\t\t\tTypeTools.applyTypeParameters(t, ps, []);",
			"\t\t\treturn \"NONE\";",
			"\t\t} catch (e:String) {",
			"\t\t\treturn e;",
			"\t\t}",
			"\t}",
			"\tstatic function checkAnon(ps:Array<TypeParameter>, freshTp:Type, tInt:Type, tStr:Type):String {",
			"\t\tfinal changed = TAnonymous(mkAnonRef(mkField(\"v\", freshTp), \"<a1>\"));",
			"\t\tfinal plainRef = mkAnonRef(mkField(\"n\", tInt), \"<a2>\");",
			"\t\tfinal kept = switch TypeTools.applyTypeParameters(TAnonymous(plainRef), ps, [tStr]) {",
			"\t\t\tcase TAnonymous(r): r == plainRef;",
			"\t\t\tcase _: false;",
			"\t\t};",
			"\t\treturn show(TypeTools.applyTypeParameters(changed, ps, [tStr])) + \",kept=\" + kept;",
			"\t}",
			"\tstatic function checkFun(ps:Array<TypeParameter>, tpT:Type, tStr:Type):String {",
			"\t\tfinal fnArgs:Array<{name:String, opt:Bool, t:Type}> = [{name: \"a\", opt: false, t: tpT}];",
			"\t\treturn show(TypeTools.applyTypeParameters(TFun(fnArgs, TDynamic(tpT)), ps, [tStr]));",
			"\t}",
			"\tstatic function checkMono(ps:Array<TypeParameter>, tpT:Type, tInt:Type, tStr:Type):String {",
			"\t\tfinal a = show(TypeTools.applyTypeParameters(mkMonoType(null, \"<m0>\"), ps, [tInt]));",
			"\t\tfinal b = show(TypeTools.applyTypeParameters(mkMonoType(tpT, \"<m1>\"), ps, [tInt]));",
			"\t\tfinal c = show(TypeTools.applyTypeParameters(mkMonoType(tInt, \"<m2>\"), ps, [tStr]));",
			"\t\treturn a + \",\" + b + \",\" + c;",
			"\t}",
			"\tstatic function checkInst(ps:Array<TypeParameter>, tpT:Type, tInt:Type, tStr:Type):Void {",
			"\t\tfinal arrRef = mkClass([], \"Array\", \"Array\", KNormal);",
			"\t\tfinal freshTp = TInst(mkClass([\"p\", \"First\"], \"T\", \"p.Mod\", KTypeParameter([])), []);",
			"\t\tfinal otherTp = TInst(mkClass([\"p\", \"Second\"], \"T\", \"p.Mod\", KTypeParameter([])), []);",
			"\t\tSys.println(\"arity=\" + checkArity(tpT, ps));",
			"\t\tSys.println(\"empty=\" + show(TypeTools.applyTypeParameters(tStr, [], [])));",
			"\t\tSys.println(\"direct=\" + show(TypeTools.applyTypeParameters(tpT, ps, [tInt])));",
			"\t\tSys.println(\"fresh=\" + show(TypeTools.applyTypeParameters(freshTp, ps, [tInt])));",
			"\t\tSys.println(\"other=\" + show(TypeTools.applyTypeParameters(otherTp, ps, [tInt])));",
			"\t\tSys.println(\"inst=\" + show(TypeTools.applyTypeParameters(TInst(arrRef, [tpT]), ps, [tStr])));",
			"\t\tSys.println(\"anon=\" + checkAnon(ps, freshTp, tInt, tStr));",
			"\t}",
			"\tstatic function checkCyclicMono(ps:Array<TypeParameter>, tStr:Type):String {",
			"\t\tfinal cell = new Stage3MonoCell();",
			"\t\tfinal mRef:Ref<Null<Type>> = {get: cell.get, toString: () -> \"<mcyc>\"};",
			"\t\tcell.set(TMono(mRef));",
			"\t\treturn show(TypeTools.applyTypeParameters(TMono(mRef), ps, [tStr]));",
			"\t}",
			"\tstatic function checkCyclicAnonChanged(ps:Array<TypeParameter>, tpT:Type, tStr:Type):String {",
			"\t\tfinal cell = new Stage3AnonCell();",
			"\t\tfinal cycRef:Ref<AnonType> = {get: cell.get, toString: () -> \"<acyc>\"};",
			"\t\tfinal cycT = TAnonymous(cycRef);",
			"\t\tfinal body:AnonType = {fields: [mkField(\"v\", tpT), mkField(\"next\", cycT)], status: AClosed};",
			"\t\tcell.set(body);",
			"\t\tswitch TypeTools.applyTypeParameters(cycT, ps, [tStr]) {",
			"\t\t\tcase TAnonymous(a):",
			"\t\t\t\tfinal fs = a.get().fields;",
			"\t\t\t\treturn show(fs[0].type) + \"->\" + showAnonHead(fs[1].type);",
			"\t\t\tcase _: return \"BAD\";",
			"\t\t}",
			"\t}",
			"\tstatic function showAnonHead(t:Type):String {",
			"\t\tswitch t {",
			"\t\t\tcase TAnonymous(a): return show(a.get().fields[0].type);",
			"\t\t\tcase _: return \"BAD\";",
			"\t\t}",
			"\t}",
			"\tstatic function checkCyclicAnonPlain(ps:Array<TypeParameter>, tInt:Type, tStr:Type):Bool {",
			"\t\tfinal cell = new Stage3AnonCell();",
			"\t\tfinal plainRef:Ref<AnonType> = {get: cell.get, toString: () -> \"<aplain>\"};",
			"\t\tfinal plainT = TAnonymous(plainRef);",
			"\t\tfinal body:AnonType = {fields: [mkField(\"n\", tInt), mkField(\"next\", plainT)], status: AClosed};",
			"\t\tcell.set(body);",
			"\t\tswitch TypeTools.applyTypeParameters(plainT, ps, [tStr]) {",
			"\t\t\tcase TAnonymous(r): return r == plainRef;",
			"\t\t\tcase _: return false;",
			"\t\t}",
			"\t}",
			"\tstatic function checkExtend(ps:Array<TypeParameter>, tpT:Type, tStr:Type):String {",
			"\t\tfinal arrRef = mkClass([], \"Array\", \"Array\", KNormal);",
			"\t\tfinal tl:Array<Type> = [TInst(arrRef, [tpT])];",
			"\t\tfinal tlRef:Ref<Array<Type>> = {get: () -> tl, toString: () -> \"<tl>\"};",
			"\t\tfinal anon:AnonType = {fields: [], status: AExtend(tlRef)};",
			"\t\tfinal extRef:Ref<AnonType> = {get: () -> anon, toString: () -> \"<ext>\"};",
			"\t\tswitch TypeTools.applyTypeParameters(TAnonymous(extRef), ps, [tStr]) {",
			"\t\t\tcase TAnonymous(a):",
			"\t\t\t\tswitch a.get().status {",
			"\t\t\t\t\tcase AExtend(mappedTl): return show(mappedTl.get()[0]);",
			"\t\t\t\t\tcase _: return \"NO_EXT\";",
			"\t\t\t\t}",
			"\t\t\tcase _: return \"NO_ANON\";",
			"\t\t}",
			"\t}",
			"\tstatic function checkCompounds(ps:Array<TypeParameter>, tpT:Type, tInt:Type, tStr:Type):Void {",
			"\t\tSys.println(\"def=\" + show(TypeTools.applyTypeParameters(mkDefType(\"p.Pair\", [tpT, tStr]), ps, [tInt])));",
			"\t\tSys.println(\"abs=\" + show(TypeTools.applyTypeParameters(mkAbsType(\"p.Wrap\", [tpT]), ps, [tInt])));",
			"\t\tSys.println(\"enum=\" + show(TypeTools.applyTypeParameters(mkEnumType(\"p.MyOpt\", [tpT]), ps, [tStr])));",
			"\t\tSys.println(\"fun=\" + checkFun(ps, tpT, tStr));",
			"\t\tSys.println(\"dyn=\" + show(TypeTools.applyTypeParameters(TDynamic(null), ps, [tInt])) + \",\" + show(TypeTools.applyTypeParameters(TDynamic(tpT), ps, [tInt])));",
			"\t\tSys.println(\"mono=\" + checkMono(ps, tpT, tInt, tStr));",
			"\t\tSys.println(\"cycles=\" + checkCyclicMono(ps, tStr) + \",\" + checkCyclicAnonChanged(ps, tpT, tStr) + \",plain=\" + checkCyclicAnonPlain(ps, tInt, tStr));",
			"\t\tSys.println(\"extend=\" + checkExtend(ps, tpT, tStr));",
			"\t}",
			"\tstatic function showMono(tm:Ref<Null<Type>>):String {",
			"\t\tfinal b:Null<Type> = tm.get();",
			"\t\tif (b == null) return \"M(null)\";",
			"\t\tswitch b {",
			"\t\t\tcase TMono(inner) if (inner == tm): return \"M(self)\";",
			"\t\t\tcase _: return \"M(\" + show(b) + \")\";",
			"\t\t}",
			"\t}",
			"\tstatic function showNamed(prefix:String, name:String, ps:Array<Type>):String {",
			"\t\tif (ps.length == 0) return prefix + name;",
			"\t\treturn prefix + name + \"<\" + showList(ps) + \">\";",
			"\t}",
			"\tstatic function showFun(args:Array<{name:String, opt:Bool, t:Type}>, ret:Type):String {",
			"\t\treturn \"F(\" + args[0].name + \":\" + show(args[0].t) + \")->\" + show(ret);",
			"\t}",
			"\tstatic function showAnon(a:Ref<AnonType>):String {",
			"\t\tfinal fs = a.get().fields;",
			"\t\treturn \"Anon(\" + fs[0].name + \":\" + show(fs[0].type) + \")\";",
			"\t}",
			"\tstatic function showDyn(inner:Null<Type>):String {",
			"\t\tif (inner == null) return \"Dyn\";",
			"\t\treturn \"Dyn<\" + show(inner) + \">\";",
			"\t}",
			"\tstatic function show(t:Type):String {",
			"\t\tswitch t {",
			"\t\t\tcase TMono(tm): return showMono(tm);",
			"\t\t\tcase TInst(c, ps): return showNamed(\"\", c.toString(), ps);",
			"\t\t\tcase TEnum(e, ps): return showNamed(\"E:\", e.toString(), ps);",
			"\t\t\tcase TType(d, ps): return showNamed(\"D:\", d.toString(), ps);",
			"\t\t\tcase TAbstract(a, ps): return showNamed(\"A:\", a.toString(), ps);",
			"\t\t\tcase TFun(args, ret): return showFun(args, ret);",
			"\t\t\tcase TAnonymous(a): return showAnon(a);",
			"\t\t\tcase TDynamic(inner): return showDyn(inner);",
			"\t\t\tcase TLazy(_): return \"Lazy\";",
			"\t\t}",
			"\t}",
			"\tstatic function showList(items:Array<Type>):String {",
			"\t\tfinal parts:Array<String> = [];",
			"\t\tfor (item in items) parts.push(show(item));",
			"\t\treturn parts.join(\",\");",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tfinal tInt = TInst(mkClass([], \"Int\", \"StdTypes\", KNormal), []);",
			"\t\tfinal tStr = TInst(mkClass([], \"String\", \"String\", KNormal), []);",
			"\t\tfinal tpT = TInst(mkClass([\"p\", \"First\"], \"T\", \"p.Mod\", KTypeParameter([])), []);",
			"\t\tfinal tp:TypeParameter = {name: \"T\", t: tpT, defaultType: null};",
			"\t\tfinal ps = [tp];",
			"\t\tcheckInst(ps, tpT, tInt, tStr);",
			"\t\tcheckTools(tInt, tStr);",
			"\t\tcheckCompounds(ps, tpT, tInt, tStr);",
			"\t}",
			"}",
			"private class Stage3MonoHolder {",
			"\tfinal value:Null<Type>;",
			"\tpublic function new(value:Null<Type>) this.value = value;",
			"\tpublic function get():Null<Type> return value;",
			"}",
			"private class Stage3MonoCell {",
			"\tvar value:Null<Type> = null;",
			"\tpublic function new() {}",
			"\tpublic function set(next:Null<Type>):Void value = next;",
			"\tpublic function get():Null<Type> return value;",
			"}",
			"private class Stage3AnonCell {",
			"\tvar value:AnonType;",
			"\tpublic function new() {",
			"\t\tfinal empty:Array<ClassField> = [];",
			"\t\tvalue = {fields: empty, status: AClosed};",
			"\t}",
			"\tpublic function set(next:AnonType):Void value = next;",
			"\tpublic function get():AnonType return value;",
			"}"
		].join("\n"));
		return dir;
	}

	/** Run `Stage3ApplyProbe` in `--interp` as reference for the native OCaml run. */
	static function runStage3ProbeInterp(root:String, stage3Dir:String):String {
		final stubDir = root + "/context_stub";
		return run("haxe", [
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			stubDir,
			"-cp",
			stage3Dir,
			"-main",
			"Stage3ApplyProbe",
			"--interp"
		]);
	}

	/** Compile `Stage3ApplyProbe` via Stage3 OCaml emitter + `dune build`, and execute it natively. */
	static function runStage3ProbeNative(root:String, stage3Dir:String):String {
		final stubDir = root + "/context_stub";
		final outDir = root + "/stage3_native/out";
		final context = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest([
			"--hxhx-no-run",
			"--hxhx-out",
			outDir,
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			stubDir,
			"-cp",
			stage3Dir,
			"-main",
			"Stage3ApplyProbe"
		], context);
		final compilerOutput = context.output.events().map(event -> event.text).join("");
		context.close(code == 0);
		require(code == 0, "Stage3 OCaml build of Stage3ApplyProbe (macro_plugin_std TypeTools) failed:\n" + compilerOutput);
		return run(outDir + "/out.exe", []);
	}

	/**
		End-to-end wire test against the real unmodified
		`packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx`, `hxhxmacrohost.MacroTypeWire`,
		and `hxhx.macro.MacroContextHostServices`:
		- Host (`M14MacroTypeToolsApplyTest`) runs `MacroContextHostServices` for `p.First`, `p.Mod`,
		  and `p.CallSite`; child (`WirePluginClient`) runs with `macro_plugin_std` + `MacroTypeWire`
		  and sends real `hxhx-macro-context.v1` requests over stdin/stdout.
		- Verifies cross-module `p.First<T>` vs `p.Mod.First<T>` typed from a separate call-site module
		  `p.CallSite` (declaring `module` is NOT overwritten by the call-site module, cached physical
		  `Ref` identity holds across RPCs, and `TypeTools.applyTypeParameters` does not collide across
		  modules in either physical or fallback owner matching).
		- Verifies typedef (`p.Mod.Pair<T>`, `private typedef PrivAlias<T>`), private class
		  (`PrivGen<T>`), `Null<T>`, and method `KTypeParameter` owner `(pack, module)` match upstream
		  Haxe 4.3.7.
		- Verifies full wire round-trip of substituted `TAnonymous` (`Pair<T>` -> `applyTypeParameters`
		  -> `TypeTools.toString`, `TypeTools.toComplexType`, `TypeTools.follow`) succeeds without
		  throwing `"this Ref was not given by the compiler"`.
		- Verifies a cyclic plugin-local `TAnonymous` sent back on the wire is rejected cleanly.
	**/
	static function runWireEndToEndTest(root:String):Void {
		final dir = root + "/wire_e2e";
		FileSystem.createDirectory(dir + "/haxe/macro");
		File.saveContent(dir + "/haxe/macro/Context.hx", [
			"package haxe.macro;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Type;",
			"import hxhxmacrohost.MacroTypeWire;",
			"class Context {",
			"\t@:allow(haxe.macro.TypeTools)",
			"\t@:allow(WirePluginClient)",
			"\tstatic var types:MacroTypeWire = null;",
			"\tpublic static function follow(t:Type, ?once:Bool):Type return types.follow(t, once == true);",
			"\tpublic static function followWithAbstracts(t:Type, ?once:Bool):Type return types.followWithAbstracts(t, once == true);",
			"\tpublic static function getPosInfos(p:Position):{file:String, min:Int, max:Int} return {file: \"probe.hx\", min: 0, max: 0};",
			"\tpublic static function unify(t1:Type, t2:Type):Bool return types.unify(t1, t2);",
			"\tpublic static function toComplexType(t:Null<Type>):Null<ComplexType> return types.toComplexType(t);",
			"}"
		].join("\n"));
		File.saveContent(dir + "/WirePluginClient.hx", [
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Printer;",
			"import haxe.macro.Type;",
			"import haxe.macro.TypeTools;",
			"import hxhxmacrohost.MacroContextWire;",
			"import hxhxmacrohost.MacroTypeWire;",
			"class WirePluginClient {",
			"\tstatic function require(cond:Bool, msg:String):Void {",
			"\t\tif (!cond) throw msg;",
			"\t}",
			"\tstatic function pos():Position return {file: \"wire.hx\", min: 0, max: 0};",
			"\tstatic function fieldExpr(cls:String, field:String):Expr {",
			"\t\treturn {pos: pos(), expr: EField({pos: pos(), expr: EConst(CIdent(cls))}, field)};",
			"\t}",
			"\tstatic function newExpr(cls:String):Expr {",
			"\t\treturn {pos: pos(), expr: ENew({pack: [], name: cls, sub: null, params: []}, [])};",
			"\t}",
			"\tstatic function rpc(payload:String):String {",
			"\t\tSys.stdout().writeString(\"REQ:\" + StringTools.urlEncode(payload) + \"\\n\");",
			"\t\tSys.stdout().flush();",
			"\t\treturn StringTools.urlDecode(Sys.stdin().readLine());",
			"\t}",
			"\tstatic function fetchAlias(wire:MacroTypeWire, canonical:String):DefType {",
			"\t\tSys.stdout().writeString(\"ALIAS:\" + canonical + \"\\n\");",
			"\t\tSys.stdout().flush();",
			"\t\tfinal payload = StringTools.urlDecode(Sys.stdin().readLine());",
			"\t\tfinal reader = MacroContextWire.value(payload);",
			"\t\tfinal aliasType = wire.readType(reader);",
			"\t\treader.finish();",
			"\t\treturn switch aliasType { case TType(r, _): r.get(); case other: throw canonical + \": \" + Std.string(other); };",
			"\t}",
			"\tstatic function switchSession(name:String):Void {",
			"\t\tSys.stdout().writeString(\"SESSION:\" + name + \"\\n\");",
			"\t\tSys.stdout().flush();",
			"\t\tfinal ack = Sys.stdin().readLine();",
			"\t\trequire(ack == \"OK\", \"session switch failed: \" + ack);",
			"\t}",
			"\tstatic function tpInfo(t:Type):{pack:String, name:String, module:String, entryRef:Ref<ClassType>} {",
			"\t\treturn switch t {",
			"\t\t\tcase TInst(r, _):",
			"\t\t\t\tfinal cls = r.get();",
			"\t\t\t\trequire(cls.kind.match(KTypeParameter(_)), \"expected KTypeParameter, got \" + Std.string(cls.kind));",
			"\t\t\t\t{pack: cls.pack.join(\".\"), name: cls.name, module: cls.module, entryRef: r};",
			"\t\t\tcase other: throw \"expected TInst KTypeParameter, got \" + Std.string(other);",
			"\t\t};",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tfinal wire = new MacroTypeWire(rpc);",
			"\t\tContext.types = wire;",
			"\t\tfinal tStr = wire.typeof(fieldExpr(\"CallSite\", \"str\"));",
			"",
			"\t\t// 1. Cross-module KTypeParameter identity from a third call-site module (p.CallSite).",
			"\t\tfinal directCls = switch wire.typeof(fieldExpr(\"CallSite\", \"directFirst\")) { case TInst(r, _): r.get(); case other: throw \"directFirst: \" + other; };",
			"\t\tfinal modFirstCls = switch wire.typeof(fieldExpr(\"CallSite\", \"modFirst\")) { case TInst(r, _): r.get(); case other: throw \"modFirst: \" + other; };",
			"\t\tfinal directTp = tpInfo(directCls.params[0].t);",
			"\t\tfinal modFirstTp = tpInfo(modFirstCls.params[0].t);",
			"\t\trequire(directTp.pack == \"p.First\" && directTp.name == \"T\" && directTp.module == \"p.First\",",
			"\t\t\t\"p.First<T> owner mismatch: \" + Std.string(directTp));",
			"\t\trequire(modFirstTp.pack == \"p.First\" && modFirstTp.name == \"T\" && modFirstTp.module == \"p.Mod\",",
			"\t\t\t\"p.Mod.First<T> owner mismatch: \" + Std.string(modFirstTp));",
			"\t\t// Cached physical Ref<ClassType> identity across separate wire RPCs (params vs fields.get()).",
			"\t\tfinal fieldTp = tpInfo(directCls.fields.get()[0].type);",
			"\t\trequire(fieldTp.entryRef == directTp.entryRef, \"wire must return identical cached Ref<ClassType> for same type-param handle\");",
			"\t\trequire(directTp.entryRef != modFirstTp.entryRef, \"distinct cross-module type parameters must have distinct Refs\");",
			"\t\t// Applying p.First<T> -> String must substitute p.First.T and NOT p.Mod.First.T.",
			"\t\trequire(TypeTools.toString(TypeTools.applyTypeParameters(directCls.fields.get()[0].type, directCls.params, [tStr])) == \"String\",",
			"\t\t\t\"p.First.value must substitute to String\");",
			"\t\tfinal untouched = TypeTools.applyTypeParameters(modFirstCls.fields.get()[0].type, directCls.params, [tStr]);",
			"\t\trequire(TypeTools.toString(untouched) == \"T\", \"p.Mod.First.value must not collide with p.First<T>: \" + TypeTools.toString(untouched));",
			"\t\t// Fallback owner check (fresh Ref wrapper with same pack/name but different module) must also not collide.",
			"\t\tfinal modClsCopy = modFirstTp.entryRef.get();",
			"\t\tfinal freshModRef:Ref<ClassType> = {get: () -> modClsCopy, toString: () -> \"p.First.T\"};",
			"\t\tfinal fallbackUntouched = TypeTools.applyTypeParameters(TInst(freshModRef, []), directCls.params, [tStr]);",
			"\t\tswitch fallbackUntouched {",
			"\t\t\tcase TInst(r, _) if (r == freshModRef):",
			"\t\t\tcase other: throw \"fresh Ref for p.Mod.First<T> collided with p.First<T>: \" + Std.string(other);",
			"\t\t}",
			"",
			"\t\t// 2. Typedef (public sub-type) and Null<T> KTypeParameter owners.",
			"\t\tfinal pairDef = fetchAlias(wire, \"p.Mod.Pair\");",
			"\t\tfinal pairTp = tpInfo(pairDef.params[0].t);",
			"\t\trequire(pairTp.pack == \"p.Pair\" && pairTp.name == \"T\" && pairTp.module == \"p.Mod\",",
			"\t\t\t\"p.Mod.Pair<T> typedef owner mismatch: \" + Std.string(pairTp));",
			"\t\tfinal nullAbs = switch wire.typeof(fieldExpr(\"CallSite\", \"nullableInt\")) { case TAbstract(r, _): r.get(); case other: throw \"null: \" + other; };",
			"\t\tfinal nullTp = tpInfo(nullAbs.params[0].t);",
			"\t\trequire(nullTp.pack == \"Null\" && nullTp.name == \"T\" && nullTp.module == \"StdTypes\",",
			"\t\t\t\"Null<T> owner mismatch: \" + Std.string(nullTp));",
			"",
			"\t\t// 3. Full wire round-trip on substituted TAnonymous (Pair<T> -> String).",
			"\t\tfinal substitutedPair = TypeTools.applyTypeParameters(pairDef.type, pairDef.params, [tStr]);",
			"\t\tfinal printed = TypeTools.toString(substitutedPair);",
			"\t\tfinal expectedPrinted = \"{ m : (x : String) -> String, c : String, ?b : Null<String>, a : String }\";",
			"\t\trequire(printed == expectedPrinted, \"substituted TAnonymous toString mismatch: \" + printed + \" vs \" + expectedPrinted);",
			"\t\tfinal ct = TypeTools.toComplexType(substitutedPair);",
			"\t\trequire(ct != null, \"substituted TAnonymous toComplexType returned null\");",
			"\t\tswitch ct {",
			"\t\t\tcase TAnonymous(fields):",
			"\t\t\t\trequire(fields.length == 4, \"substituted TAnonymous toComplexType field count: \" + fields.length);",
			"\t\t\t\tfinal printedCt = new Printer().printComplexType(ct);",
			"\t\t\t\trequire(printedCt.indexOf(\"function m(x:String):String\") >= 0",
			"\t\t\t\t\t&& printedCt.indexOf(\"final var c(default, never) : String\") >= 0",
			"\t\t\t\t\t&& printedCt.indexOf(\"@:optional\") >= 0",
			"\t\t\t\t\t&& printedCt.indexOf(\"b(default, default) : StdTypes.Null<String>\") >= 0",
			"\t\t\t\t\t&& printedCt.indexOf(\"a(default, default) : String\") >= 0,",
			"\t\t\t\t\t\"substituted TAnonymous toComplexType mismatch: \" + printedCt);",
			"\t\t\tcase other: throw \"expected TAnonymous ComplexType, got \" + Std.string(other);",
			"\t\t}",
			"\t\tfinal followed = TypeTools.follow(substitutedPair, false);",
			"\t\tswitch followed {",
			"\t\t\tcase TAnonymous(a):",
			"\t\t\t\tfinal fs = a.get().fields;",
			"\t\t\t\trequire(fs.length == 4, \"followed substituted TAnonymous field count: \" + fs.length);",
			"\t\t\t\trequire(TypeTools.toString(followed) == expectedPrinted, \"followed TAnonymous toString: \" + TypeTools.toString(followed));",
			"\t\t\tcase other: throw \"expected TAnonymous from follow, got \" + Std.string(other);",
			"\t\t}",
			"",
			"\t\t// 4. Cyclic plugin-local TAnonymous sent back on wire fails cleanly instead of looping.",
			"\t\tvar cycAnon:AnonType = {fields: [], status: AClosed};",
			"\t\tfinal cycRef:Ref<AnonType> = {get: () -> cycAnon, toString: () -> \"<cyc>\"};",
			"\t\tfinal sampleField = switch substitutedPair { case TAnonymous(a): a.get().fields[0]; case _: throw 0; };",
			"\t\tcycAnon = {fields: [{",
			"\t\t\tname: \"self\", type: TAnonymous(cycRef), isPublic: true, isExtern: false, isFinal: false, isAbstract: false,",
			"\t\t\tparams: [], meta: sampleField.meta, kind: FVar(AccNormal, AccNormal), expr: sampleField.expr, pos: sampleField.pos,",
			"\t\t\tdoc: null, overloads: sampleField.overloads",
			"\t\t}], status: AClosed};",
			"\t\tvar cycErr = \"NONE\";",
			"\t\ttry { TypeTools.toString(TAnonymous(cycRef)); } catch (e:String) { cycErr = e; }",
			"\t\trequire(cycErr == \"macro context: invalid: cyclic plugin-local TAnonymous cannot be sent to the compiler\",",
			"\t\t\t\"expected cyclic TAnonymous wire error, got: \" + cycErr);",
			"",
			"\t\t// 5. Private class, private typedef, and method KTypeParameter owners in p.Mod.",
			"\t\tswitchSession(\"mod\");",
			"\t\tfinal modWire = new MacroTypeWire(rpc);",
			"\t\tfinal privGenCls = switch modWire.typeof(fieldExpr(\"Mod\", \"pg\")) { case TInst(r, _): r.get(); case other: throw \"pg: \" + other; };",
			"\t\tfinal privGenTp = tpInfo(privGenCls.params[0].t);",
			"\t\trequire(privGenTp.pack == \"p._Mod.PrivGen\" && privGenTp.module == \"p.Mod\", \"PrivGen<T> mismatch: \" + Std.string(privGenTp));",
			"\t\tfinal privAliasDef = fetchAlias(modWire, \"p.Mod.PrivAlias\");",
			"\t\tfinal privAliasTp = tpInfo(privAliasDef.params[0].t);",
			"\t\trequire(privAliasTp.pack == \"p._Mod.PrivAlias\" && privAliasTp.module == \"p.Mod\", \"PrivAlias<T> mismatch: \" + Std.string(privAliasTp));",
			"\t\tfinal modClassCls = switch modWire.typeof(newExpr(\"Mod\")) { case TInst(r, _): r.get(); case other: throw \"Mod: \" + other; };",
			"\t\tvar shadowTpChecked = false;",
			"\t\tfor (field in modClassCls.fields.get()) {",
			"\t\t\tif (field.name == \"shadow\") {",
			"\t\t\t\tswitch field.type {",
			"\t\t\t\t\tcase TFun([arg], _):",
			"\t\t\t\t\t\tfinal stp = tpInfo(arg.t);",
			"\t\t\t\t\t\trequire(stp.pack == \"shadow\" && stp.name == \"T\" && stp.module == \"p.Mod\",",
			"\t\t\t\t\t\t\t\"method shadow<T> mismatch: \" + Std.string(stp));",
			"\t\t\t\t\t\tshadowTpChecked = true;",
			"\t\t\t\t\tcase other: throw \"shadow field type: \" + Std.string(other);",
			"\t\t\t\t}",
			"\t\t\t}",
			"\t\t}",
			"\t\trequire(shadowTpChecked, \"Mod.shadow method KTypeParameter was not checked\");",
			"\t\tSys.stdout().writeString(\"WIRE_E2E:PASS\\n\");",
			"\t\tSys.stdout().flush();",
			"\t}",
			"}"
		].join("\n"));

		// Compiler host side: build multi-module TyperIndex + MacroContextHostServices.
		function parseMod(path:String, file:String, src:String):ResolvedModule {
			return new ResolvedModule(path, file, ParserStage.parse(src, file));
		}
		final firstMod = parseMod("p.First", "p/First.hx", ["package p;", "class First<T> { public var value:T; }"].join("\n"));
		final modMod = parseMod("p.Mod", "p/Mod.hx", [
			"package p;",
			"class First<T> { public var value:T; }",
			"private class PrivGen<T> { public var value:T; }",
			"typedef Pair<T> = { var a:T; @:optional var b:T; final c:T; function m(x:T):T; };",
			"private typedef PrivAlias<T> = { var v:T; };",
			"class Mod {",
			"\tpublic static final pg:PrivGen<Int> = null;",
			"\tpublic static final pa:PrivAlias<Int> = null;",
			"\tpublic function new() {}",
			"\tpublic function shadow<T>(x:T):T return x;",
			"}"
		].join("\n"));
		final callSiteMod = parseMod("p.CallSite", "p/CallSite.hx", [
			"package p;",
			"import p.Mod;",
			"import p.First;",
			"class CallSite {",
			"\tstatic final directFirst:p.First<Int> = null;",
			"\tstatic final modFirst:p.Mod.First<Int> = null;",
			"\tstatic final pair:p.Mod.Pair<Int> = null;",
			"\tstatic final nullableInt:Null<Int> = null;",
			"\tstatic final str:String = \"\";",
			"}"
		].join("\n"));
		final modules = [firstMod, modMod, callSiteMod];
		final index = TyperIndex.buildHeaders(modules);
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready(modules);

		function hostServicesFor(mod:ResolvedModule, pkg:String, name:String):hxhx.macro.MacroContextServices {
			final decl = ResolvedModule.getParsed(mod).getDecl();
			final dirs = HxModuleDecl.getDirectives(decl);
			final rdirs = TyperStage.resolveModuleDirectives(dirs, pkg, name, index, loader);
			final file = ResolvedModule.getFilePath(mod);
			final typer:hxhx.macro.MacroCallTyper = {
				context: new TyperContext(index, file, ResolvedModule.getModulePath(mod), pkg, dirs, name, loader, rdirs),
				loader: loader
			};
			return MacroContextHostServices.forCall(file, null, typer);
		}

		var activeServices = hostServicesFor(callSiteMod, "p", "CallSite");
		final process = new sys.io.Process("haxe", [
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			dir,
			"-cp",
			"packages/hxhx-core/src",
			"-main",
			"WirePluginClient",
			"--interp"
		]);
		var passed = false;
		try {
			while (true) {
				final line = process.stdout.readLine();
				if (line == "WIRE_E2E:PASS") {
					passed = true;
					break;
				} else if (StringTools.startsWith(line, "SESSION:")) {
					final target = line.substr("SESSION:".length);
					require(target == "mod", "unknown wire test session: " + target);
					activeServices = hostServicesFor(modMod, "p", "Mod");
					process.stdin.writeString("OK\n");
					process.stdin.flush();
				} else if (StringTools.startsWith(line, "ALIAS:")) {
					final canonical = line.substr("ALIAS:".length);
					final decl = index.getTypeDeclaration(canonical);
					require(decl != null, "missing typedef declaration: " + canonical);
					final declCtx = decl.getContext();
					final paramIds = decl.getParameterIds();
					final bodyCtx:TyTypeDeclaration.TyTypeResolutionContext = {
						packagePath: declCtx.packagePath,
						modulePath: declCtx.modulePath,
						directives: declCtx.directives,
						filePath: declCtx.filePath,
						position: declCtx.position,
						parameters: paramIds
					};
					final resolvedBody = index.resolveTypeUse(TyType.unresolved(decl.getShortName(), [for (id in paramIds) TyType.typeParameter(id)]), bodyCtx)
						.getType();
					final aliasDef = new TyAliasDefinition(decl);
					aliasDef.bind(resolvedBody);
					TyAliasDefinition.seal([aliasDef]);
					final writer = MacroContextWire.response();
					writer.string("TType");
					writer.int(MacroTypeHandles.issue("typedef:" + aliasDef.getCanonicalName(), Alias(aliasDef)));
					writer.string(declCtx.packagePath + "." + decl.getShortName());
					writer.count(0);
					process.stdin.writeString(StringTools.urlEncode(writer.toString()) + "\n");
					process.stdin.flush();
				} else if (StringTools.startsWith(line, "REQ:")) {
					final request = StringTools.urlDecode(line.substr("REQ:".length));
					final response = MacroContextHostServices.handle(activeServices, request);
					process.stdin.writeString(StringTools.urlEncode(response) + "\n");
					process.stdin.flush();
				} else {
					throw "unexpected line from WirePluginClient: " + line;
				}
			}
		} catch (eof:haxe.io.Eof) {}
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0 && passed, "WirePluginClient failed (exit=" + code + "):\n" + errors);
	}

	static function compareOutput(label:String, actual:String, expected:String):Void {
		final actualLines = StringTools.trim(actual).split("\n");
		final expectedLines = StringTools.trim(expected).split("\n");
		require(actualLines.length == expectedLines.length,
			label
			+ " line count mismatch ("
			+ actualLines.length
			+ " vs "
			+ expectedLines.length
			+ "):\nactual:\n"
			+ actual
			+ "\nexpected:\n"
			+ expected);
		for (index in 0...expectedLines.length)
			require(actualLines[index] == expectedLines[index],
				label
				+ " line "
				+ (index + 1)
				+ " differs from upstream Haxe 4.3.7:\n  hxhx:     "
				+ actualLines[index]
				+ "\n  upstream: "
				+ expectedLines[index]);
	}

	static function run(command:String, arguments:Array<String>):String {
		final process = new sys.io.Process(command, arguments);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, command + " " + arguments.join(" ") + " exited " + code + ":\n" + errors + "\n" + output);
		return output;
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}
}
