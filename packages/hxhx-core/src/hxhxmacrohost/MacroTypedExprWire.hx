package hxhxmacrohost;

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;

/**
	Plugin-side wire decoder for `haxe.macro.Context.typeExpr` (`context.typeExpr`).

	Why this lives in a dedicated module separate from `MacroTypeWire`
	- `MacroTypeWire` already owns type-handle tables, `Ref.get` record decoders, and type
	  serialization. Keeping `TypedExpr` decoding here avoids mega-file gravity and keeps each
	  `hxhxmacrohost` module small for Stage3 OCaml plugin builds while maintaining a strictly
	  acyclic dependency graph (`MacroTypedExprWire` -> `MacroTypeWire`).
	- `readTypedExprDef` dispatches through flat small helpers (`readTypedExprPrimaryDef`,
	  `readTypedExprCompoundDef`, `readTypedExprControlDef`, `readTypedExprMiscDef`) rather than
	  one 28-arm nested value switch, avoiding deep nested lowering chains during plugin emission.
**/
class MacroTypedExprWire {
	/**
		`e` typed at the macro call (`Context.typeExpr`): decodes the full compiler-built
		`TypedExpr` tree (expression structure, positions, types, and `TVar` identities).
	**/
	public static function typeExpr(wire:MacroTypeWire, e:Expr):TypedExpr {
		final writer = MacroContextWire.request(MacroContextWire.TYPE_EXPR);
		writer.expr(e);
		return decode(wire, wire.response(writer.toString()), e.pos);
	}

	/** A locally typed initializer uses the same record and variable identities. */
	public static function decode(wire:MacroTypeWire, reader:MacroSyntaxWireReader, pos:Position):TypedExpr {
		final typed = readTypedExpr(wire, reader, new MacroTypedExprTVarCache(), pos, true);
		reader.finish();
		return typed;
	}

	/** Decode a delayed ClassField.expr using the same binding table as Context.typeExpr. */
	public static function method(wire:MacroTypeWire, handle:Int):TypedExpr
		return readMethodBody(wire, handle, new MacroTypedExprTVarCache());

	static function readMethodBody(wire:MacroTypeWire, handle:Int, vars:MacroTypedExprTVarCache):TypedExpr {
		final reader = wire.record(handle, "method");
		#if reflaxe_wire_host
		if (reader.absent()) {
			reader.finish();
			return null;
		}
		#end
		final typed = readTypedExpr(wire, reader, vars, null, true);
		reader.finish();
		return typed;
	}

	static function readTypedExpr(wire:MacroTypeWire, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache, rootPos:Null<Position>,
			isRoot:Bool):TypedExpr {
		final tag = reader.string();
		final def = readTypedExprDef(wire, tag, reader, vars, rootPos);
		final decodedPos = reader.position();
		final nodePos = isRoot && rootPos != null && samePositionFacts(decodedPos, rootPos) ? rootPos : decodedPos;
		final nodeType = wire.readType(reader);
		final result:TypedExpr = {expr: def, pos: nodePos, t: nodeType};
		return result;
	}

	static function readTypedExprDef(wire:MacroTypeWire, tag:String, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache,
			rootPos:Null<Position>):TypedExprDef {
		final primary = readTypedExprPrimaryDef(wire, tag, reader, vars, rootPos);
		if (primary != null)
			return primary;
		final compound = readTypedExprCompoundDef(wire, tag, reader, vars, rootPos);
		if (compound != null)
			return compound;
		final control = readTypedExprControlDef(wire, tag, reader, vars, rootPos);
		if (control != null)
			return control;
		final misc = readTypedExprMiscDef(wire, tag, reader, vars, rootPos);
		if (misc != null)
			return misc;
		throw "macro context: invalid: unknown typed expression tag `" + tag + "`";
	}

	static function readTypedExprPrimaryDef(wire:MacroTypeWire, tag:String, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache,
			rootPos:Null<Position>):Null<TypedExprDef> {
		if (tag == "TConst")
			return TConst(readTConstant(reader));
		if (tag == "TLocal")
			return TLocal(readTVar(wire, reader, vars));
		if (tag == "TArray") {
			final left = readTypedExpr(wire, reader, vars, rootPos, false);
			final right = readTypedExpr(wire, reader, vars, rootPos, false);
			return TArray(left, right);
		}
		if (tag == "TBinop") {
			final op = reader.binop();
			final left = readTypedExpr(wire, reader, vars, rootPos, false);
			final right = readTypedExpr(wire, reader, vars, rootPos, false);
			return TBinop(op, left, right);
		}
		if (tag == "TField") {
			final receiver = readTypedExpr(wire, reader, vars, rootPos, false);
			final access = readFieldAccess(wire, reader);
			return TField(receiver, access);
		}
		if (tag == "TTypeExpr")
			return TTypeExpr(readModuleType(wire, reader));
		if (tag == "TParenthesis")
			return TParenthesis(readTypedExpr(wire, reader, vars, rootPos, false));
		return null;
	}

	static function readTypedExprCompoundDef(wire:MacroTypeWire, tag:String, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache,
			rootPos:Null<Position>):Null<TypedExprDef> {
		if (tag == "TObjectDecl")
			return readTypedObjectDecl(wire, reader, vars, rootPos);
		if (tag == "TArrayDecl")
			return TArrayDecl(readTypedExprList(wire, reader, vars, rootPos));
		if (tag == "TCall") {
			final callee = readTypedExpr(wire, reader, vars, rootPos, false);
			final args = readTypedExprList(wire, reader, vars, rootPos);
			return TCall(callee, args);
		}
		if (tag == "TNew") {
			final cls = wire.classRef(reader);
			final params = wire.readTypes(reader);
			final args = readTypedExprList(wire, reader, vars, rootPos);
			return TNew(cls, params, args);
		}
		if (tag == "TUnop") {
			final op = reader.unop();
			final postFix = reader.bool();
			final inner = readTypedExpr(wire, reader, vars, rootPos, false);
			return TUnop(op, postFix, inner);
		}
		if (tag == "TFunction")
			return readTypedFunctionDef(wire, reader, vars, rootPos);
		if (tag == "TVar") {
			final v = readTVar(wire, reader, vars);
			final init:Null<TypedExpr> = reader.absent() ? null : readTypedExpr(wire, reader, vars, rootPos, false);
			return TVar(v, init);
		}
		if (tag == "TBlock")
			return TBlock(readTypedExprList(wire, reader, vars, rootPos));
		return null;
	}

	static function readTypedObjectDecl(wire:MacroTypeWire, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache, rootPos:Null<Position>):TypedExprDef {
		final total = reader.count();
		final fields:Array<{name:String, expr:TypedExpr}> = [];
		for (_ in 0...total) {
			final name = reader.string();
			final value = readTypedExpr(wire, reader, vars, rootPos, false);
			final entry:{name:String, expr:TypedExpr} = {name: name, expr: value};
			fields.push(entry);
		}
		return TObjectDecl(fields);
	}

	static function readTypedFunctionDef(wire:MacroTypeWire, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache, rootPos:Null<Position>):TypedExprDef {
		final argCount = reader.count();
		final args:Array<{v:TVar, value:Null<TypedExpr>}> = [];
		for (_ in 0...argCount) {
			final v = readTVar(wire, reader, vars);
			final defaultVal:Null<TypedExpr> = reader.absent() ? null : readTypedExpr(wire, reader, vars, rootPos, false);
			final arg:{v:TVar, value:Null<TypedExpr>} = {v: v, value: defaultVal};
			args.push(arg);
		}
		final retType = wire.readType(reader);
		final body = readTypedExpr(wire, reader, vars, rootPos, false);
		final fn:TFunc = {args: args, t: retType, expr: body};
		return TFunction(fn);
	}

	static function readTypedExprControlDef(wire:MacroTypeWire, tag:String, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache,
			rootPos:Null<Position>):Null<TypedExprDef> {
		if (tag == "TFor") {
			final v = readTVar(wire, reader, vars);
			final iterable = readTypedExpr(wire, reader, vars, rootPos, false);
			final body = readTypedExpr(wire, reader, vars, rootPos, false);
			return TFor(v, iterable, body);
		}
		if (tag == "TIf") {
			final cond = readTypedExpr(wire, reader, vars, rootPos, false);
			final thenBranch = readTypedExpr(wire, reader, vars, rootPos, false);
			final elseBranch:Null<TypedExpr> = reader.absent() ? null : readTypedExpr(wire, reader, vars, rootPos, false);
			return TIf(cond, thenBranch, elseBranch);
		}
		if (tag == "TWhile") {
			final cond = readTypedExpr(wire, reader, vars, rootPos, false);
			final body = readTypedExpr(wire, reader, vars, rootPos, false);
			final normalWhile = reader.bool();
			return TWhile(cond, body, normalWhile);
		}
		if (tag == "TSwitch")
			return readTypedSwitchDef(wire, reader, vars, rootPos);
		if (tag == "TTry")
			return readTypedTryDef(wire, reader, vars, rootPos);
		if (tag == "TReturn") {
			final inner:Null<TypedExpr> = reader.absent() ? null : readTypedExpr(wire, reader, vars, rootPos, false);
			return TReturn(inner);
		}
		if (tag == "TBreak")
			return TBreak;
		if (tag == "TContinue")
			return TContinue;
		return null;
	}

	static function readTypedSwitchDef(wire:MacroTypeWire, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache, rootPos:Null<Position>):TypedExprDef {
		final scrutinee = readTypedExpr(wire, reader, vars, rootPos, false);
		final caseCount = reader.count();
		final cases:Array<{values:Array<TypedExpr>, expr:TypedExpr}> = [];
		for (_ in 0...caseCount) {
			final values = readTypedExprList(wire, reader, vars, rootPos);
			final body = readTypedExpr(wire, reader, vars, rootPos, false);
			final entry:{values:Array<TypedExpr>, expr:TypedExpr} = {values: values, expr: body};
			cases.push(entry);
		}
		final edef:Null<TypedExpr> = reader.absent() ? null : readTypedExpr(wire, reader, vars, rootPos, false);
		return TSwitch(scrutinee, cases, edef);
	}

	static function readTypedTryDef(wire:MacroTypeWire, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache, rootPos:Null<Position>):TypedExprDef {
		final tryBody = readTypedExpr(wire, reader, vars, rootPos, false);
		final catchCount = reader.count();
		final catches:Array<{v:TVar, expr:TypedExpr}> = [];
		for (_ in 0...catchCount) {
			final v = readTVar(wire, reader, vars);
			final body = readTypedExpr(wire, reader, vars, rootPos, false);
			final entry:{v:TVar, expr:TypedExpr} = {v: v, expr: body};
			catches.push(entry);
		}
		return TTry(tryBody, catches);
	}

	static function readTypedExprMiscDef(wire:MacroTypeWire, tag:String, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache,
			rootPos:Null<Position>):Null<TypedExprDef> {
		if (tag == "TThrow")
			return TThrow(readTypedExpr(wire, reader, vars, rootPos, false));
		if (tag == "TCast") {
			final inner = readTypedExpr(wire, reader, vars, rootPos, false);
			final moduleType:Null<ModuleType> = reader.absent() ? null : readModuleType(wire, reader);
			return TCast(inner, moduleType);
		}
		if (tag == "TMeta") {
			final meta = reader.metadataEntry();
			final inner = readTypedExpr(wire, reader, vars, rootPos, false);
			return TMeta(meta, inner);
		}
		if (tag == "TEnumParameter") {
			final inner = readTypedExpr(wire, reader, vars, rootPos, false);
			final ef = wire.enumField(reader);
			final index = reader.int();
			return TEnumParameter(inner, ef, index);
		}
		if (tag == "TEnumIndex")
			return TEnumIndex(readTypedExpr(wire, reader, vars, rootPos, false));
		if (tag == "TIdent")
			return TIdent(reader.string());
		return null;
	}

	static function readTypedExprList(wire:MacroTypeWire, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache, rootPos:Null<Position>):Array<TypedExpr> {
		final total = reader.count();
		final out:Array<TypedExpr> = [];
		for (_ in 0...total)
			out.push(readTypedExpr(wire, reader, vars, rootPos, false));
		return out;
	}

	static function readTConstant(reader:MacroSyntaxWireReader):TConstant {
		final tag = reader.string();
		return switch tag {
			case "TInt": TInt(reader.int());
			case "TFloat": TFloat(reader.string());
			case "TString": TString(reader.string());
			case "TBool": TBool(reader.bool());
			case "TNull": TNull;
			case "TThis": TThis;
			case "TSuper": TSuper;
			case _: throw "macro context: invalid: unknown TConstant tag `" + tag + "`";
		};
	}

	static function readFieldAccess(wire:MacroTypeWire, reader:MacroSyntaxWireReader):FieldAccess {
		final tag = reader.string();
		return switch tag {
			case "FInstance":
				final cls = wire.classRef(reader);
				final params = wire.readTypes(reader);
				final field = wire.localClassField(wire.classField(reader));
				FInstance(cls, params, field);
			case "FStatic":
				final cls = wire.classRef(reader);
				final field = wire.localClassField(wire.classField(reader));
				FStatic(cls, field);
			case "FAnon":
				FAnon(wire.localClassField(wire.classField(reader)));
			case "FDynamic":
				FDynamic(reader.string());
			case "FClosure":
				final owner:Null<{c:Ref<ClassType>, params:Array<Type>}> = if (reader.absent()) {
					null;
				} else {
					final cls = wire.classRef(reader);
					final params = wire.readTypes(reader);
					final pair:{c:Ref<ClassType>, params:Array<Type>} = {c: cls, params: params};
					pair;
				};
				final field = wire.localClassField(wire.classField(reader));
				FClosure(owner, field);
			case "FEnum":
				final en = wire.enumRef(reader);
				final ef = wire.enumField(reader);
				FEnum(en, ef);
			case _:
				throw "macro context: invalid: unknown FieldAccess tag `" + tag + "`";
		};
	}

	static function readModuleType(wire:MacroTypeWire, reader:MacroSyntaxWireReader):ModuleType {
		final tag = reader.string();
		return switch tag {
			case "TClassDecl": TClassDecl(wire.classRef(reader));
			case "TEnumDecl": TEnumDecl(wire.enumRef(reader));
			case "TTypeDecl": TTypeDecl(wire.defRef(reader));
			case "TAbstract": TAbstract(wire.abstractRef(reader));
			case _: throw "macro context: invalid: unknown ModuleType tag `" + tag + "`";
		};
	}

	static function readTVar(wire:MacroTypeWire, reader:MacroSyntaxWireReader, vars:MacroTypedExprTVarCache):TVar {
		final id = reader.int();
		final name = reader.string();
		final varType = wire.readType(reader);
		final capture = reader.bool();
		final isStatic = reader.bool();
		final localVariable = #if reflaxe_host true #else false #end;
		final meta = wire.metaAccess(reader, -1, localVariable);
		#if reflaxe_wire_host
		final hasExtra = !reader.absent();
		final extraParams:Null<Array<TypeParameter>> = hasExtra ? wire.typeParameters(reader) : null;
		final extraExprHandle:Null<Int> = hasExtra && !reader.absent() ? reader.int() : null;
		#end
		final existing = vars.find(id);
		if (existing != null)
			return existing;
		#if reflaxe_wire_host
		final extra:Null<{params:Array<TypeParameter>, expr:Null<TypedExpr>}> = hasExtra ? {params: extraParams, expr: null} : null;
		#end
		final created:TVar = {
			id: id,
			name: name,
			t: varType,
			capture: capture,
			#if reflaxe_wire_host
			extra: extra,
			#else
			extra: null,
			#end
			meta: meta,
			isStatic: isStatic
		};
		vars.remember(id, created);
		#if reflaxe_wire_host
		if (extra != null && extraExprHandle != null)
			extra.expr = readMethodBody(wire, extraExprHandle, vars);
		#end
		return created;
	}

	static function samePositionFacts(left:Position, right:Position):Bool {
		final leftFacts:MacroSyntaxWire.MacroSyntaxWirePosition = cast left;
		final rightFacts:MacroSyntaxWire.MacroSyntaxWirePosition = cast right;
		return leftFacts.file == rightFacts.file && leftFacts.min == rightFacts.min && leftFacts.max == rightFacts.max;
	}
}

/**
	Per-decode `TVar` identity table for `MacroTypedExprWire.readTypedExpr`.

	Keeping parallel arrays avoids `IntMap` abstract conversions in Stage3 OCaml plugins while
	ensuring every `TLocal(v)` referencing the same variable ID receives the exact same `TVar`
	record as its declaration (`TVar`, `TFunction`, `TFor`, `TTry`).
**/
private class MacroTypedExprTVarCache {
	final ids:Array<Int>;
	final entries:Array<TVar>;

	public function new() {
		ids = [];
		entries = [];
	}

	public function find(id:Int):Null<TVar> {
		for (index in 0...ids.length)
			if (ids[index] == id)
				return entries[index];
		return null;
	}

	public function remember(id:Int, entry:TVar):TVar {
		ids.push(id);
		entries.push(entry);
		return entry;
	}
}
