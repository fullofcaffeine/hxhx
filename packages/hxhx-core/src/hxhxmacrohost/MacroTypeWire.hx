package hxhxmacrohost;

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;

/**
	`haxe.macro.Type` values in a project-macro plugin, built from the compiler's answers.

	Why
	- `Context.typeof`, `Context.typeExpr`, `Context.resolveType`, `Context.getType`,
	  `Context.follow`, `Context.followWithAbstracts`, `Context.unify`, `Context.getLocalType`,
	  `Context.getExpectedType`, `TypeTools.toString`, `Context.toComplexType`, and `Ref.get` need
	  the compiler's types. A plugin cannot type code itself, so each is a `hxhx-macro-context.v1`
	  request (`MacroContextWire`).
	- Upstream encodes types the same way (Haxe 4.3.7 `src/macro/macroApi.ml`, lines 1181-1245):
	  the shape of a type travels by value, and every `Ref` is a handle that the compiler reads
	  when the macro calls `get()`.

	What (the format; `hxhx.macro.MacroTypeExport` writes it on the compiler side)
	- A type is a tag and its payload:
	  `TMono` ref; `TEnum`, `TInst`, `TType`, `TAbstract` ref and parameters; `TFun` the arguments
	  (name, optional, type) and the result; `TAnonymous` ref; `TDynamic` an optional type.
	  `TLazy` from the compiler is forced before sending, while plugin-local `TLazy` thunks passed
	  back (`toString`, `follow`, `unify`, `toComplexType`) are forced with cycle and depth guards.
	- A ref is the handle (`int`) and the text `toString()` returns.
	- `context.typeExpr` answers a type, as `context.typeof` does; `type.toString` sends a type as
	  `type.follow` does and answers upstream's text for it (`s_type`).
	- `type.refGet` answers one record: `class`, `enum`, `typedef`, `abstract`, `anonymous`,
	  `mono` (an optional type), or `fields` (class fields). A record of a kind starts with the
	  base type facts: pack, name, module, position, private, extern, parameters, metadata, doc.
	- Handles are the compiler's (`hxhx.macro.MacroTypeHandles`): valid for the macro call or hook lifecycle
	  that received them. A stale or unknown handle is an `invalid` error.

	How
	- `typeof`, `typeExpr`, `follow`, `toString`, and each `Ref.get` send one request through `call` (in a plugin,
	  `HxHxMacroModuleHost.call_host`). A compile error comes back as `haxe.macro.Expr.Error`,
	  which macro code may catch, as with upstream's typing errors.
	- Each `Ref` this decoder builds is remembered with its handle (`MacroTypeRefHandles`, one
	  typed store per kind, cached by handle and compared by identity), so `follow`, `toString`,
	  and `toComplexType` can send compiler-issued refs back and repeated decodes preserve physical
	  `Ref` identity (`==`). A plugin-local `TAnonymous` ref (such as one produced by
	  `TypeTools.applyTypeParameters`) has no compiler handle and travels inline as
	  `TAnonymousInline`; other plugin-built refs remain `invalid`.
	- Every closure has an expression body that calls a method: the Stage3 emitter's block-bodied
	  closures cannot return a nullable value or a structure, and cannot loop over an array
	  (haxe_ocaml-kmm68).
	- Facts hxhx does not provide yet are absent or empty (see
	  `docs/00-project/EXPRESSION_MACRO_ARGUMENT_PLAN.md`, "Types in project macros").
	  `BaseType.meta.add` and `remove` mutate the compiler's per-request metadata overlay via
	  `type.metaAdd` / `type.metaRemove` and update the local `MetaAccess` snapshot immediately;
	  field-level `MetaAccess.add` / `remove` and `BaseType.exclude` still fail as `unsupported`.
	  Every class carries a constructor slot. Generation exposes static initializers on
	  their fields and instance initializers in the constructor body.
	- `typeExpr` decodes full compiler-built `haxe.macro.Type.TypedExpr` trees (all `TypedExprDef`,
	  `FieldAccess`, `ModuleType`, and canonical `TVar` identity via `MacroTypeWireTVarCache`).
	  `TYPED_EXPR_BODY_PLACEHOLDER` is retained only as a legacy sentinel constant.
**/
@:allow(hxhxmacrohost.MacroTypedExprWire)
class MacroTypeWire {
	/** Legacy placeholder identifier constant retained for compatibility checks. */
	public static inline final TYPED_EXPR_BODY_PLACEHOLDER:String = "<hxhx:typed-expr-body-unsupported>";

	/** Bounded nesting depth when forcing chained plugin-local `TLazy` thunks before wire serialization. */
	static inline final MAX_LAZY_DEPTH:Int = 64;

	final call:String->String;
	final readMethod:Null<(MacroTypeWire, Int) -> TypedExpr>;

	// Standalone passes share preprocessed declarations. Only WireHost also freezes monomorphs.
	static inline final CACHE_DECLARATIONS = #if reflaxe_host true #else false #end;
	static inline final CACHE_MONOS = #if reflaxe_wire_host true #else false #end;

	var generation:Int = 0;
	final classRefs:MacroTypeRefHandles<ClassType>;
	final enumRefs:MacroTypeRefHandles<EnumType>;
	final defRefs:MacroTypeRefHandles<DefType>;
	final abstractRefs:MacroTypeRefHandles<AbstractType>;
	final anonRefs:MacroTypeRefHandles<AnonType>;
	final monoRefs:MacroTypeRefHandles<Null<Type>>;

	public function new(call:String->String, ?readMethod:(MacroTypeWire, Int) -> TypedExpr) {
		this.call = call;
		this.readMethod = readMethod;
		classRefs = new MacroTypeRefHandles(CACHE_DECLARATIONS, currentGeneration);
		enumRefs = new MacroTypeRefHandles(CACHE_DECLARATIONS, currentGeneration);
		defRefs = new MacroTypeRefHandles(CACHE_DECLARATIONS, currentGeneration);
		abstractRefs = new MacroTypeRefHandles(CACHE_DECLARATIONS, currentGeneration);
		anonRefs = new MacroTypeRefHandles(CACHE_DECLARATIONS, currentGeneration);
		monoRefs = new MacroTypeRefHandles(CACHE_MONOS, currentGeneration);
	}

	function currentGeneration():Int
		return generation;

	/**
		Drop all cached handle-to-`Ref` mappings at a macro call boundary.

		Because the compiler invalidates earlier-call handles (`MacroTypeHandles.beginCall`) and
		may reset handle numbering across request restores (`MacroTypeHandles.reset`), a long-lived
		plugin worker clears its per-call `Ref` tables before ordinary macro calls. Lifecycle hooks
		share the same handles and reverse mappings until the worker closes.
	**/
	public function resetRefs():Void {
		generation++;
		classRefs.clear();
		enumRefs.clear();
		defRefs.clear();
		abstractRefs.clear();
		anonRefs.clear();
		monoRefs.clear();
	}

	/** The type of `e` at the macro call (`Context.typeof`). */
	public function typeof(e:Expr):Type {
		final writer = MacroContextWire.request(MacroContextWire.TYPEOF);
		writer.expr(e);
		return answer(writer.toString());
	}

	/** Upstream's text for `t` (`TypeTools.toString`, which is `s_type` in the compiler). */
	public function toString(t:Type):String {
		final writer = MacroContextWire.request(MacroContextWire.TYPE_TO_STRING);
		type(writer, t);
		final reader = response(writer.toString());
		final text = reader.string();
		reader.finish();
		return text;
	}

	/** Convert `t` to a `ComplexType` (`Context.toComplexType` / `TypeTools.toComplexType`). */
	public function toComplexType(t:Null<Type>):Null<ComplexType> {
		if (t == null)
			return null;
		final writer = MacroContextWire.request(MacroContextWire.TO_COMPLEX_TYPE);
		type(writer, t);
		final reader = response(writer.toString());
		final complex = reader.optionalComplexType();
		reader.finish();
		return complex;
	}

	/** `t` without its typedefs, monomorphs, and `Null` (`Context.follow`); one step when `once`. */
	public function follow(t:Type, once:Bool):Type {
		final writer = MacroContextWire.request(MacroContextWire.FOLLOW);
		type(writer, t);
		writer.bool(once);
		return answer(writer.toString());
	}

	/**
		`t` without its monomorphs, typedefs, `Null`, and non-`@:coreType` abstracts
		(`Context.followWithAbstracts`); one typedef/abstract step when `once`.
	**/
	public function followWithAbstracts(t:Type, once:Bool):Type {
		final writer = MacroContextWire.request(MacroContextWire.FOLLOW_WITH_ABSTRACTS);
		type(writer, t);
		writer.bool(once);
		return answer(writer.toString());
	}

	/** Resolve syntax-level `t` in the macro call's context (`Context.resolveType`), reporting errors at `pos`. */
	public function resolveType(t:ComplexType, pos:Position):Type {
		final writer = MacroContextWire.request(MacroContextWire.RESOLVE_TYPE);
		writer.complexType(t);
		writer.position(pos);
		return answer(writer.toString());
	}

	/** Resolve a type by module/type path (`Context.getType`); throws a `String` error if missing. */
	public function getType(name:String):Type {
		final writer = MacroContextWire.request(MacroContextWire.GET_TYPE);
		writer.string(name == null ? "" : name);
		return answer(writer.toString());
	}

	/** Request a distinct compiler handle so later unification is visible through the same ref. */
	public function makeMonomorph():Type
		return answer(MacroContextWire.request(MacroContextWire.MAKE_MONOMORPH).toString());

	/** Return whether `t1` unifies with `t2` under Haxe's directional unification rules (`Context.unify`). */
	public function unify(t1:Type, t2:Type):Bool {
		final writer = MacroContextWire.request(MacroContextWire.UNIFY);
		type(writer, t1);
		type(writer, t2);
		final reader = response(writer.toString());
		final unified = reader.bool();
		reader.finish();
		return unified;
	}

	/** The current type in/on which the macro was called (`Context.getLocalType`), or `null` when none exists. */
	public function getLocalType():Null<Type>
		return optionalAnswer(MacroContextWire.request(MacroContextWire.GET_LOCAL_TYPE).toString());

	/** The type expected at the macro call site (`Context.getExpectedType`), or `null` when none is known. */
	public function getExpectedType():Null<Type>
		return optionalAnswer(MacroContextWire.request(MacroContextWire.GET_EXPECTED_TYPE).toString());

	function answer(request:String):Type {
		final reader = response(request);
		final result = readType(reader);
		reader.finish();
		return result;
	}

	function optionalAnswer(request:String):Null<Type> {
		final reader = response(request);
		final result:Null<Type> = reader.absent() ? null : readType(reader);
		reader.finish();
		return result;
	}

	/**
		The reader of the compiler's answer. A positioned compile error is thrown as
		`haxe.macro.Expr.Error` (`typeof`, `typeExpr`, `resolveType`); a positionless compile error
		is thrown as a plain `String` (`getType` missing type), matching Haxe 4.3.7.
	**/
	function response(request:String):MacroSyntaxWireReader {
		final payload = call(request);
		final failure = MacroContextWire.failureOf(payload);
		if (failure.failed && failure.kind == MacroContextWire.ERROR) {
			if (failure.position != null)
				throw new haxe.macro.Expr.Error(failure.message, failure.position);
			throw failure.message;
		}
		return MacroContextWire.value(payload);
	}

	function record(handle:Int, kind:String):MacroSyntaxWireReader {
		final writer = MacroContextWire.request(MacroContextWire.REF_GET);
		writer.int(handle);
		final reader = response(writer.toString());
		final found = reader.string();
		if (found != kind)
			throw "macro context: invalid: type handle " + handle + " is a `" + found + "`, not a `" + kind + "`";
		return reader;
	}

	// Types from the compiler.

	public function readType(reader:MacroSyntaxWireReader):Type {
		final name = reader.string();
		return switch name {
			case "TMono":
				final ref = monoRef(reader);
				TMono(ref);
			case "TEnum":
				final ref = enumRef(reader);
				final params = readTypes(reader);
				TEnum(ref, params);
			case "TInst":
				final ref = classRef(reader);
				final params = readTypes(reader);
				TInst(ref, params);
			case "TType":
				final ref = defRef(reader);
				final params = readTypes(reader);
				TType(ref, params);
			case "TFun":
				final total = reader.count();
				final args:Array<{name:String, opt:Bool, t:Type}> = [];
				for (_ in 0...total) {
					final argName = reader.string();
					final opt = reader.bool();
					final argType = readType(reader);
					final arg:{name:String, opt:Bool, t:Type} = {name: argName, opt: opt, t: argType};
					args.push(arg);
				}
				final ret = readType(reader);
				TFun(args, ret);
			case "TAnonymous":
				final ref = anonRef(reader);
				TAnonymous(ref);
			case "TDynamic":
				final inner:Null<Type> = reader.absent() ? null : readType(reader);
				TDynamic(inner);
			case "TAbstract":
				final ref = abstractRef(reader);
				final params = readTypes(reader);
				TAbstract(ref, params);
			case _:
				throw "macro context: invalid: unknown type tag `" + name + "`";
		};
	}

	/** Fetch the sealed program through the same decoder and Ref stores as Context.getType. */
	public function hookTypes():Array<Type> {
		final reader = response(MacroContextWire.request(MacroContextWire.HOOK_TYPES).toString());
		final types = readTypes(reader);
		reader.finish();
		return types;
	}

	public function hookModules():Array<ModuleType> {
		final modules = new Array<ModuleType>();
		for (type in hookTypes())
			switch type {
				case TInst(ref, _):
					modules.push(TClassDecl(ref));
				case TEnum(ref, _):
					modules.push(TEnumDecl(ref));
				case TType(ref, _):
					modules.push(TTypeDecl(ref));
				case TAbstract(ref, _):
					modules.push(TAbstract(ref));
				case _:
					throw "macro context: invalid: expected a module declaration";
			}
		return modules;
	}

	function readTypes(reader:MacroSyntaxWireReader):Array<Type> {
		final total = reader.count();
		final out:Array<Type> = [];
		for (_ in 0...total)
			out.push(readType(reader));
		return out;
	}

	// Interning preserves physical identity even for refs whose values can change.

	function classRef(reader:MacroSyntaxWireReader):Ref<ClassType> {
		final handle = reader.int();
		final label = reader.string();
		final cached = classRefs.refForHandle(handle);
		if (cached != null)
			return cached;
		final entryRef:Ref<ClassType> = {get: () -> classType(record(handle, "class"), handle), toString: () -> label};
		return classRefs.remember(entryRef, handle);
	}

	function enumRef(reader:MacroSyntaxWireReader):Ref<EnumType> {
		final handle = reader.int();
		final label = reader.string();
		final cached = enumRefs.refForHandle(handle);
		if (cached != null)
			return cached;
		final entryRef:Ref<EnumType> = {get: () -> enumType(record(handle, "enum"), handle), toString: () -> label};
		return enumRefs.remember(entryRef, handle);
	}

	function defRef(reader:MacroSyntaxWireReader):Ref<DefType> {
		final handle = reader.int();
		final label = reader.string();
		final cached = defRefs.refForHandle(handle);
		if (cached != null)
			return cached;
		final entryRef:Ref<DefType> = {get: () -> defType(record(handle, "typedef"), handle), toString: () -> label};
		return defRefs.remember(entryRef, handle);
	}

	function abstractRef(reader:MacroSyntaxWireReader):Ref<AbstractType> {
		final handle = reader.int();
		final label = reader.string();
		final cached = abstractRefs.refForHandle(handle);
		if (cached != null)
			return cached;
		final entryRef:Ref<AbstractType> = {get: () -> abstractType(record(handle, "abstract"), handle), toString: () -> label};
		return abstractRefs.remember(entryRef, handle);
	}

	function anonRef(reader:MacroSyntaxWireReader):Ref<AnonType> {
		final handle = reader.int();
		final label = reader.string();
		final cached = anonRefs.refForHandle(handle);
		if (cached != null)
			return cached;
		final entryRef:Ref<AnonType> = {get: () -> anonType(record(handle, "anonymous")), toString: () -> label};
		return anonRefs.remember(entryRef, handle);
	}

	function monoRef(reader:MacroSyntaxWireReader):Ref<Null<Type>> {
		final handle = reader.int();
		final label = reader.string();
		final cached = monoRefs.refForHandle(handle);
		if (cached != null)
			return cached;
		// A bound method, not a closure: the emitter's closures cannot return a nullable value.
		final binding = new MacroTypeMonoRef(monoBinding, handle);
		final entryRef:Ref<Null<Type>> = {get: binding.get, toString: () -> label};
		return monoRefs.remember(entryRef, handle);
	}

	function fieldsRef(reader:MacroSyntaxWireReader):Ref<Array<ClassField>> {
		final handle = reader.int();
		final label = reader.string();
		final fields = new MacroWireValue<Array<ClassField>>(() -> fieldList(handle), currentGeneration, CACHE_DECLARATIONS);
		return {get: fields.get, toString: () -> label};
	}

	function monoBinding(handle:Int):Null<Type> {
		final found = record(handle, "mono");
		final bound:Null<Type> = found.absent() ? null : readType(found);
		found.finish();
		return bound;
	}

	function fieldList(handle:Int):Array<ClassField> {
		final found = record(handle, "fields");
		final fields = classFields(found);
		found.finish();
		return fields;
	}

	/** Keep inline readers concrete. Stage3 cannot emit a closure returning a free type parameter. */
	function localFields(value:Array<ClassField>, label:String):Ref<Array<ClassField>> {
		final local = new MacroWireValue<Array<ClassField>>(() -> value, currentGeneration, false);
		return {get: local.get, toString: () -> label};
	}

	function localTypes(value:Array<Type>, label:String):Ref<Array<Type>> {
		final local = new MacroWireValue<Array<Type>>(() -> value, currentGeneration, false);
		return {get: local.get, toString: () -> label};
	}

	/** A ref wrapping one inline `ClassField` sent inside a `TypedExpr` `FieldAccess` node. */
	function localClassField(value:ClassField):Ref<ClassField> {
		final label = value.name;
		final local = new MacroWireValue<ClassField>(() -> value, currentGeneration, false);
		return {get: local.get, toString: () -> label};
	}

	function localMetaAccess():MetaAccess {
		final state = new MacroTypeMetaAccess(call, -1, []);
		final access:MetaAccess = {
			get: () -> state.get(),
			extract: name -> state.extract(name),
			add: (name, params, pos) -> state.add(name, params, pos),
			remove: name -> state.remove(name),
			has: name -> state.has(name)
		};
		return access;
	}

	// Records.

	function classType(reader:MacroSyntaxWireReader, handle:Int):ClassType {
		final base = baseType(reader, handle);
		final kind = classKind(reader);
		final isInterface = reader.bool();
		final isFinal = reader.bool();
		final isAbstract = reader.bool();
		final superClass:Null<{t:Ref<ClassType>, params:Array<Type>}> = reader.absent() ? null : classApplication(reader);
		final interfaceTotal = reader.count();
		final interfaces:Array<{t:Ref<ClassType>, params:Array<Type>}> = [];
		for (_ in 0...interfaceTotal)
			interfaces.push(classApplication(reader));
		final fields = fieldsRef(reader);
		final statics = fieldsRef(reader);
		final constructor = reader.absent() ? null : localClassField(classField(reader));
		#if reflaxe_wire_host
		final init = reader.absent() ? null : methodBody(reader.int());
		final overrides = [for (field in classFields(reader)) localClassField(field)];
		#else
		final init:Null<TypedExpr> = null;
		final overrides:Array<Ref<ClassField>> = [];
		#end
		reader.finish();
		final value:ClassType = {
			pack: base.pack,
			name: base.name,
			module: base.module,
			pos: base.pos,
			isPrivate: base.isPrivate,
			isExtern: base.isExtern,
			params: base.params,
			meta: base.meta,
			doc: base.doc,
			exclude: base.exclude,
			kind: kind,
			isInterface: isInterface,
			isFinal: isFinal,
			isAbstract: isAbstract,
			superClass: superClass,
			interfaces: interfaces,
			fields: fields,
			statics: statics,
			constructor: constructor,
			init: init,
			overrides: overrides
		};
		return value;
	}

	function classApplication(reader:MacroSyntaxWireReader):{t:Ref<ClassType>, params:Array<Type>} {
		final ref = classRef(reader);
		final params = readTypes(reader);
		final value:{t:Ref<ClassType>, params:Array<Type>} = {t: ref, params: params};
		return value;
	}

	function classKind(reader:MacroSyntaxWireReader):ClassKind {
		final name = reader.string();
		return switch name {
			case "KNormal": KNormal;
			case "KTypeParameter":
				final constraints = readTypes(reader);
				KTypeParameter(constraints);
			case "KModuleFields":
				final module = reader.string();
				KModuleFields(module);
			case "KGeneric": KGeneric;
			#if reflaxe_wire_host
			case "KGenericInstance":
				final application = classApplication(reader);
				KGenericInstance(application.t, application.params);
			#end
			case "KMacroType": KMacroType;
			case "KGenericBuild": KGenericBuild;
			case "KAbstractImpl": KAbstractImpl(abstractRef(reader));
			case "KExpr": KExpr(reader.expr());
			case _: throw "macro context: invalid: unknown class kind `" + name + "`";
		};
	}

	function enumType(reader:MacroSyntaxWireReader, handle:Int):EnumType {
		final base = baseType(reader, handle);
		final total = reader.count();
		final names:Array<String> = [];
		// `new StringMap()`, not `new Map()`: the Stage3 emitter builds `new Map()` through the
		// abstract's `toStringMap` as a different object than its native map methods expect.
		final table = new haxe.ds.StringMap<EnumField>();
		for (_ in 0...total) {
			final field = enumField(reader);
			names.push(field.name);
			table.set(field.name, field);
		}
		final constructs:Map<String, EnumField> = table;
		reader.finish();
		final value:EnumType = {
			pack: base.pack,
			name: base.name,
			module: base.module,
			pos: base.pos,
			isPrivate: base.isPrivate,
			isExtern: base.isExtern,
			params: base.params,
			meta: base.meta,
			doc: base.doc,
			exclude: base.exclude,
			constructs: constructs,
			names: names
		};
		return value;
	}

	function enumField(reader:MacroSyntaxWireReader):EnumField {
		final name = reader.string();
		final fieldType = readType(reader);
		final pos = reader.position();
		final index = reader.int();
		final meta = metaAccess(reader, -1);
		final doc = reader.optionalString();
		final params = typeParameters(reader);
		final value:EnumField = {
			name: name,
			type: fieldType,
			pos: pos,
			meta: meta,
			index: index,
			doc: doc,
			params: params
		};
		return value;
	}

	function defType(reader:MacroSyntaxWireReader, handle:Int):DefType {
		final base = baseType(reader, handle);
		final target = readType(reader);
		reader.finish();
		final value:DefType = {
			pack: base.pack,
			name: base.name,
			module: base.module,
			pos: base.pos,
			isPrivate: base.isPrivate,
			isExtern: base.isExtern,
			params: base.params,
			meta: base.meta,
			doc: base.doc,
			exclude: base.exclude,
			type: target
		};
		return value;
	}

	function abstractType(reader:MacroSyntaxWireReader, handle:Int):AbstractType {
		final base = baseType(reader, handle);
		final underlying = readType(reader);
		final impl:Null<Ref<ClassType>> = reader.absent() ? null : classRef(reader);
		final from = casts(reader);
		final to = casts(reader);
		final binops:Array<{op:Binop, field:ClassField}> = [];
		final unops:Array<{op:Unop, postFix:Bool, field:ClassField}> = [];
		#if reflaxe_wire_host
		for (_ in 0...reader.count()) {
			final op = reader.binop();
			binops.push({op: op, field: classField(reader)});
		}
		for (_ in 0...reader.count()) {
			final op = reader.unop();
			final postFix = reader.bool();
			unops.push({op: op, postFix: postFix, field: classField(reader)});
		}
		final array = classFields(reader);
		final resolve = reader.absent() ? null : classField(reader);
		final resolveWrite = reader.absent() ? null : classField(reader);
		#else
		final array:Array<ClassField> = [];
		final resolve:Null<ClassField> = null;
		final resolveWrite:Null<ClassField> = null;
		#end
		reader.finish();
		final value:AbstractType = {
			pack: base.pack,
			name: base.name,
			module: base.module,
			pos: base.pos,
			isPrivate: base.isPrivate,
			isExtern: base.isExtern,
			params: base.params,
			meta: base.meta,
			doc: base.doc,
			exclude: base.exclude,
			type: underlying,
			impl: impl,
			binops: binops,
			unops: unops,
			from: from,
			to: to,
			array: array,
			resolve: resolve,
			resolveWrite: resolveWrite
		};
		return value;
	}

	/** Implicit casts; hxhx sends only their types, so `field` is null. */
	function casts(reader:MacroSyntaxWireReader):Array<{t:Type, field:Null<ClassField>}> {
		final total = reader.count();
		final out:Array<{t:Type, field:Null<ClassField>}> = [];
		for (_ in 0...total) {
			final castType = readType(reader);
			#if reflaxe_wire_host
			final field = reader.absent() ? null : classField(reader);
			#else
			final field:Null<ClassField> = null;
			#end
			final entry:{t:Type, field:Null<ClassField>} = {t: castType, field: field};
			out.push(entry);
		}
		return out;
	}

	function anonType(reader:MacroSyntaxWireReader):AnonType {
		final fields = classFields(reader);
		final statusName = reader.string();
		final status:AnonStatus = switch statusName {
			case "AClosed": AClosed;
			case "AOpened": AOpened;
			case "AConst": AConst;
			#if reflaxe_wire_host
			case "AClassStatics": AClassStatics(classRef(reader));
			case "AEnumStatics": AEnumStatics(enumRef(reader));
			case "AAbstractStatics": AAbstractStatics(abstractRef(reader));
			#end
			case "AExtend":
				final bases = readTypes(reader);
				AExtend(localTypes(bases, "extends(" + bases.length + ")"));
			case _: throw "macro context: invalid: unknown structure status `" + statusName + "`";
		};
		reader.finish();
		final value:AnonType = {fields: fields, status: status};
		return value;
	}

	function classFields(reader:MacroSyntaxWireReader):Array<ClassField> {
		final total = reader.count();
		final out:Array<ClassField> = [];
		for (_ in 0...total)
			out.push(classField(reader));
		return out;
	}

	function classField(reader:MacroSyntaxWireReader):ClassField {
		final name = reader.string();
		final fieldType = readType(reader);
		final isPublic = reader.bool();
		final isExtern = reader.bool();
		final isFinal = reader.bool();
		final isAbstract = reader.bool();
		final params = typeParameters(reader);
		final meta = metaAccess(reader, -1);
		final kind = fieldKind(reader);
		final pos = reader.position();
		final doc = reader.optionalString();
		final overloads = reader.absent() ? localFields([], "overloads") : fieldsRef(reader);
		final source = reader.string();
		final expression = switch source {
			case "method": new MacroFieldExpression(methodBody, reader.int()).get;
			case "absent": MacroFieldExpression.absent;
			case "unsupported": MacroTypeUnavailable.typedExpression;
			case _: throw "macro context: invalid: unknown field expression kind " + source;
		};
		final value:ClassField = {
			name: name,
			type: fieldType,
			isPublic: isPublic,
			isExtern: isExtern,
			isFinal: isFinal,
			isAbstract: isAbstract,
			params: params,
			meta: meta,
			kind: kind,
			expr: new MacroWireValue<Null<TypedExpr>>(expression, currentGeneration, CACHE_DECLARATIONS).get,
			pos: pos,
			doc: doc,
			overloads: overloads
		};
		return value;
	}

	/** The plugin supplies the typed-expression reader to avoid a native module cycle. */
	function methodBody(handle:Int):TypedExpr {
		if (readMethod == null)
			throw "macro context: unsupported: no typed-expression reader installed";
		return readMethod(this, handle);
	}

	function fieldKind(reader:MacroSyntaxWireReader):FieldKind {
		final name = reader.string();
		return switch name {
			case "FVar":
				final read = varAccess(reader);
				final write = varAccess(reader);
				FVar(read, write);
			case "FMethod":
				final kind = methodKind(reader);
				FMethod(kind);
			case _: throw "macro context: invalid: unknown field kind `" + name + "`";
		};
	}

	function varAccess(reader:MacroSyntaxWireReader):VarAccess {
		final name = reader.string();
		return switch name {
			case "AccNormal": AccNormal;
			case "AccNo": AccNo;
			case "AccNever": AccNever;
			case "AccCall": AccCall;
			case "AccInline": AccInline;
			case "AccCtor": AccCtor;
			#if reflaxe_wire_host
			case "AccResolve": AccResolve;
			#end
			case "AccRequire":
				final required = reader.string();
				final message = reader.optionalString();
				AccRequire(required, message);
			case _: throw "macro context: invalid: unknown variable access `" + name + "`";
		};
	}

	function methodKind(reader:MacroSyntaxWireReader):MethodKind {
		final name = reader.string();
		return switch name {
			case "MethNormal": MethNormal;
			case "MethInline": MethInline;
			case "MethDynamic": MethDynamic;
			case "MethMacro": MethMacro;
			case _: throw "macro context: invalid: unknown method kind `" + name + "`";
		};
	}

	function baseType(reader:MacroSyntaxWireReader, handle:Int):BaseType {
		final pack = readStrings(reader);
		final name = reader.string();
		final module = reader.string();
		final pos = reader.position();
		final isPrivate = reader.bool();
		final isExtern = reader.bool();
		final params = typeParameters(reader);
		final meta = metaAccess(reader, handle);
		final doc = reader.optionalString();
		final value:BaseType = {
			pack: pack,
			name: name,
			module: module,
			pos: pos,
			isPrivate: isPrivate,
			isExtern: isExtern,
			params: params,
			meta: meta,
			doc: doc,
			exclude: () -> throw "macro context: unsupported: excluding a type (BaseType.exclude) is not available in hxhx yet"
		};
		return value;
	}

	function readStrings(reader:MacroSyntaxWireReader):Array<String> {
		final total = reader.count();
		final out:Array<String> = [];
		for (_ in 0...total)
			out.push(reader.string());
		return out;
	}

	function typeParameters(reader:MacroSyntaxWireReader):Array<TypeParameter> {
		final total = reader.count();
		final out:Array<TypeParameter> = [];
		for (_ in 0...total) {
			final name = reader.string();
			final parameterType = readType(reader);
			final defaultType:Null<Type> = reader.absent() ? null : readType(reader);
			final parameter:TypeParameter = {name: name, t: parameterType, defaultType: defaultType};
			out.push(parameter);
		}
		return out;
	}

	/**
		Metadata as the compiler sent it. When `handle >= 0` (`BaseType` records), `add` and
		`remove` forward to the compiler over `type.metaAdd` / `type.metaRemove` and update the
		local snapshot immediately; when `handle < 0` (field records or unbacked test values),
		reads stay local and mutations fail with an explicit unsupported error.
		A standalone generation TVar instead owns its metadata for the duration of its tree.
	**/
	function metaAccess(reader:MacroSyntaxWireReader, handle:Int, localVariable:Bool = false):MetaAccess {
		final read = reader.optionalMetadata();
		final entries:Metadata = read == null ? [] : read;
		final state = new MacroTypeMetaAccess(call, handle, entries, localVariable);
		final access:MetaAccess = {
			get: () -> state.get(),
			extract: name -> state.extract(name),
			add: (name, params, pos) -> state.add(name, params, pos),
			remove: name -> state.remove(name),
			has: name -> state.has(name)
		};
		return access;
	}

	// Types sent back (`follow`, `toString`, `toComplexType`).

	public function type(writer:MacroSyntaxWireWriter, t:Type):Void {
		writeTypeWithAnons(writer, t, [], [], 0);
	}

	function writeTypeWithAnons(writer:MacroSyntaxWireWriter, t:Type, activeAnons:Array<Ref<AnonType>>, activeLazy:Array<Void->Type>, lazyDepth:Int):Void {
		switch t {
			case TMono(monoHandle):
				writer.string("TMono");
				writer.int(monoRefs.handleOf(monoHandle));
			case TEnum(enumHandle, params):
				writer.string("TEnum");
				writer.int(enumRefs.handleOf(enumHandle));
				writeTypesWithAnons(writer, params, activeAnons, activeLazy, lazyDepth);
			case TInst(classHandle, params):
				writer.string("TInst");
				writer.int(classRefs.handleOf(classHandle));
				writeTypesWithAnons(writer, params, activeAnons, activeLazy, lazyDepth);
			case TType(defHandle, params):
				writer.string("TType");
				writer.int(defRefs.handleOf(defHandle));
				writeTypesWithAnons(writer, params, activeAnons, activeLazy, lazyDepth);
			case TFun(args, ret):
				writer.string("TFun");
				writer.count(args.length);
				for (arg in args) {
					writer.string(arg.name);
					writer.bool(arg.opt);
					writeTypeWithAnons(writer, arg.t, activeAnons, activeLazy, lazyDepth);
				}
				writeTypeWithAnons(writer, ret, activeAnons, activeLazy, lazyDepth);
			case TAnonymous(anonHandle):
				if (anonRefs.hasHandle(anonHandle)) {
					writer.string("TAnonymous");
					writer.int(anonRefs.handleOf(anonHandle));
				} else {
					writeInlineAnon(writer, anonHandle, activeAnons, activeLazy, lazyDepth);
				}
			case TDynamic(inner):
				writer.string("TDynamic");
				if (inner == null)
					writer.absent();
				else
					writeTypeWithAnons(writer, inner, activeAnons, activeLazy, lazyDepth);
			case TAbstract(abstractHandle, params):
				writer.string("TAbstract");
				writer.int(abstractRefs.handleOf(abstractHandle));
				writeTypesWithAnons(writer, params, activeAnons, activeLazy, lazyDepth);
			case TLazy(f):
				writeLazyType(writer, f, activeAnons, activeLazy, lazyDepth);
		}
	}

	function writeLazyType(writer:MacroSyntaxWireWriter, f:Void->Type, activeAnons:Array<Ref<AnonType>>, activeLazy:Array<Void->Type>, lazyDepth:Int):Void {
		if (f == null)
			throw "macro context: invalid: TLazy thunk cannot be null";
		for (seen in activeLazy)
			if (seen == f)
				throw "macro context: invalid: cyclic plugin-local TLazy cannot be sent to the compiler";
		if (lazyDepth >= MAX_LAZY_DEPTH)
			throw "macro context: invalid: TLazy nesting exceeds depth limit (" + MAX_LAZY_DEPTH + ")";
		activeLazy.push(f);
		final resolved = f();
		if (resolved == null)
			throw "macro context: invalid: TLazy thunk returned null";
		writeTypeWithAnons(writer, resolved, activeAnons, activeLazy, lazyDepth + 1);
		activeLazy.pop();
	}

	function writeTypesWithAnons(writer:MacroSyntaxWireWriter, values:Array<Type>, activeAnons:Array<Ref<AnonType>>, activeLazy:Array<Void->Type>,
			lazyDepth:Int):Void {
		writer.count(values.length);
		for (value in values)
			writeTypeWithAnons(writer, value, activeAnons, activeLazy, lazyDepth);
	}

	function writeInlineAnon(writer:MacroSyntaxWireWriter, anonHandle:Ref<AnonType>, activeAnons:Array<Ref<AnonType>>, activeLazy:Array<Void->Type>,
			lazyDepth:Int):Void {
		for (seen in activeAnons)
			if (seen == anonHandle)
				throw "macro context: invalid: cyclic plugin-local TAnonymous cannot be sent to the compiler";
		activeAnons.push(anonHandle);
		final anon = anonHandle.get();
		writer.string("TAnonymousInline");
		writer.count(anon.fields.length);
		for (field in anon.fields)
			writeInlineAnonField(writer, field, activeAnons, activeLazy, lazyDepth);
		activeAnons.pop();
	}

	function writeInlineAnonField(writer:MacroSyntaxWireWriter, field:ClassField, activeAnons:Array<Ref<AnonType>>, activeLazy:Array<Void->Type>,
			lazyDepth:Int):Void {
		writer.string(field.name);
		writeTypeWithAnons(writer, field.type, activeAnons, activeLazy, lazyDepth);
		writer.bool(field.isPublic);
		writer.bool(field.isFinal);
		final isOptional = field.meta != null && field.meta.has(":optional");
		writer.bool(isOptional);
		final metaNames:Array<String> = [];
		if (field.meta != null) {
			for (entry in field.meta.get())
				metaNames.push(entry.name);
		}
		writer.strings(metaNames);
		switch field.kind {
			case FVar(read, write):
				writer.string("FVar");
				writer.string(varAccessName(read, false));
				writer.string(varAccessName(write, true));
			case FMethod(_):
				writer.string("FMethod");
		}
	}

	static function varAccessName(access:VarAccess, isWrite:Bool):String {
		return switch access {
			case AccNo: "null";
			case AccNever: "never";
			case AccCall: isWrite ? "set" : "get";
			case _: "default";
		};
	}
}
