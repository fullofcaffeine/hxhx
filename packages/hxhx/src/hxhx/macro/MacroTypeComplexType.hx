package hxhx.macro;

import TyAnonymousField.TyAnonymousFieldKind;
import haxe.macro.Expr;

/**
	Convert a compiler `TyType` into a public `haxe.macro.Expr.ComplexType` for a project macro's
	`Context.toComplexType` / `TypeTools.toComplexType` (`type.toComplexType` host request).

	Why
	- Upstream's `Context.toComplexType` runs in the compiler (`to_complex_type`,
	  `src/typing/typeload.ml`) because a `Type` carries compiler refs (`ClassType`, `EnumType`,
	  `DefType`, `AbstractType`, `AnonType`, `TMono`). A project-macro plugin holds only handles to
	  those compiler types (`MacroTypeWire`), so the compiler builds the `ComplexType` and returns
	  it over `MacroContextWire`.

	What
	- Follows upstream Haxe 4.3.7's `to_complex_type` representation:
	  - Unbound monomorphs (`TMono`), null literals, and open values return `null`, and any outer
		type containing a `null` child (for example `Array<Unknown<0>>`) also returns `null`.
	  - `StdTypes` core primitives (`Int`, `Float`, `Bool`, `Void`) and `Null<T>` use
		`{pack: [], name: "StdTypes", sub: <name>, params: ...}`; `String` and `Dynamic` use
		`{pack: [], name: <name>, sub: null, params: ...}`.
	  - Nominal types (`Class`, `Enum`, `Abstract`) and typedef aliases keep their declaring module
		path (`pack`, module `name`, and `sub` when the type name differs from the module name) and
		type arguments. Private types omit package and module qualifiers (`pack: []`,
		`name: shortName`, `sub: null`), matching upstream's `to_complex_type`.
	  - Function types wrap named parameters in `TNamed` and optional parameters in `TOptional`,
		preserving the parameter's `Null<T>` wrapper as upstream's `to_complex_type` does.
	  - Anonymous structures list fields in descending name order (upstream's map fold order),
		preserving `@:optional` and `Null<T>` on optional fields and using `FProp`/`FFun` shapes.
	  - Known gap: a typedef that the typer already followed converts as its target type
		(matching `MacroTypeText`).
**/
class MacroTypeComplexType {
	final index:TyperIndex;
	final callFile:String;
	final lookupNominal:String->Null<TyNominalInfo>;

	function new(index:TyperIndex, callFile:String, ?lookupNominal:String->Null<TyNominalInfo>) {
		this.index = index;
		this.callFile = callFile;
		this.lookupNominal = lookupNominal != null ? lookupNominal : name -> index.getByFullName(name);
	}

	/** Convert `type` to a `ComplexType`, or `null` when `type` contains an unbound monomorph. */
	public static function build(type:TyType, index:TyperIndex, callFile:String, ?lookupNominal:String->Null<TyNominalInfo>):Null<ComplexType> {
		if (type == null)
			return null;
		return new MacroTypeComplexType(index, callFile, lookupNominal).convert(type);
	}

	function convert(type:TyType):Null<ComplexType> {
		if (type.isUnknown() || type.isNullLiteral() || type.isOpenValue())
			return null;
		if (type.isNoNormalCompletion())
			return TPath({
				pack: [],
				name: "Dynamic",
				sub: null,
				params: []
			});
		final classScheme = type.getClassValueScheme();
		if (classScheme != null)
			return convert(classScheme.preview());
		if (type.isAbstractMeta()) {
			final params = typeParams(type.getTypeArguments());
			if (params == null)
				return null;
			return TPath({
				pack: [],
				name: "Abstract",
				sub: null,
				params: params
			});
		}
		if (type.isNullable()) {
			final inner = convert(type.unwrapNull());
			if (inner == null)
				return null;
			return TPath({
				pack: [],
				name: "StdTypes",
				sub: "Null",
				params: [TPType(inner)]
			});
		}
		final alias = type.getAliasDefinition();
		if (alias != null) {
			final params = typeParams(type.getTypeArguments());
			if (params == null)
				return null;
			final decl = alias.getDeclaration();
			return TPath(moduleTypePath(decl.getModulePath(), decl.getShortName(), decl.getVisibility() == HxVisibility.Private, params));
		}
		if (type.isDynamic()) {
			final arguments = type.getTypeArguments();
			if (arguments.length == 1) {
				final inner = convert(arguments[0]);
				if (inner == null)
					return null;
				return TPath({
					pack: [],
					name: "Dynamic",
					sub: null,
					params: [TPType(inner)]
				});
			}
			return TPath({
				pack: [],
				name: "Dynamic",
				sub: null,
				params: []
			});
		}
		if (type.isPrimitive()) {
			final name = type.getDisplay();
			if (name == "String")
				return TPath({
					pack: [],
					name: "String",
					sub: null,
					params: []
				});
			return TPath({
				pack: [],
				name: "StdTypes",
				sub: name,
				params: []
			});
		}
		final identity = type.getNominalIdentity();
		if (identity != null) {
			final info = lookupNominal(identity.getCanonicalName());
			if (info == null)
				throw new MacroTypeUnsupported("the type `" + type.getDisplay() + "` has no declaration in this compilation");
			final params = typeParams(type.getTypeArguments());
			if (params == null)
				return null;
			return TPath(moduleTypePath(info.getModulePath(), info.getShortName(), info.getVisibility() == HxVisibility.Private, params));
		}
		if (type.isFunction()) {
			final args = new Array<ComplexType>();
			for (parameter in type.getFunctionParameters()) {
				var argCt = convert(parameter.type);
				if (argCt == null)
					return null;
				if (parameter.name != null && parameter.name.length > 0)
					argCt = TNamed(parameter.name, argCt);
				if (parameter.isOptional)
					argCt = TOptional(argCt);
				args.push(argCt);
			}
			final result = type.getFunctionReturn();
			final retCt = convert(result == null ? TyType.unknown() : result);
			if (retCt == null)
				return null;
			return TFunction(args, retCt);
		}
		if (type.isAnonymous())
			return anonymousType(type);
		if (type.isTypeParameter()) {
			final parameter = type.getTypeParameterIdentity();
			final name = parameter == null ? type.getDisplay() : parameter.getName();
			return TPath({
				pack: [],
				name: name,
				sub: null,
				params: []
			});
		}
		throw new MacroTypeUnsupported("the type `" + type.getDisplay() + "` cannot be converted to ComplexType in hxhx yet");
	}

	function typeParams(types:Array<TyType>):Null<Array<TypeParam>> {
		final out = new Array<TypeParam>();
		final unknownPos:Position = {file: callFile, min: 0, max: 0};
		for (type in types) {
			if (type.isConstExpr()) {
				out.push(TPExpr(HxConstTypeParam.toMacroExpr(type.getConstExprLiteral(), unknownPos)));
				continue;
			}
			final converted = convert(type);
			if (converted == null)
				return null;
			out.push(TPType(converted));
		}
		return out;
	}

	static function moduleTypePath(modulePath:String, shortName:String, isPrivate:Bool, params:Array<TypeParam>):TypePath {
		if (isPrivate)
			return {
				pack: [],
				name: shortName,
				sub: null,
				params: params
			};
		final segments = modulePath.split(".");
		final moduleName = segments.pop();
		final sub = shortName == moduleName ? null : shortName;
		return {
			pack: segments,
			name: moduleName,
			sub: sub,
			params: params
		};
	}

	function anonymousType(type:TyType):Null<ComplexType> {
		final sorted = type.getAnonymousFields().copy();
		sorted.sort((left, right) -> left.name < right.name ? 1 : left.name > right.name ? -1 : 0);
		final out = new Array<Field>();
		final unknownPos:Position = {file: callFile, min: 0, max: 0};
		for (field in sorted) {
			final pos = field.position == null
				|| !MacroSyntaxPositions.isKnown(field.position) ? unknownPos : new MacroSyntaxPositions(callFile).export(field.position);
			final meta:Metadata = [];
			if (field.isOptional)
				meta.push({name: ":optional", params: [], pos: unknownPos});
			final access:Array<Access> = [field.visibility == HxVisibility.Private ? APrivate : APublic];
			final kind:FieldType = switch field.kind {
				case Variable(isFinal, get, set):
					final fieldType = field.isOptional && !field.type.isNullable() ? TyType.nullable(field.type) : field.type;
					final ct = convert(fieldType);
					if (ct == null)
						return null;
					final getAcc = get == null || get.length == 0 ? "default" : get;
					if (isFinal) {
						access.push(AFinal);
						FProp(getAcc, "never", ct, null);
					} else {
						final setAcc = set == null || set.length == 0 ? "default" : set;
						FProp(getAcc, setAcc, ct, null);
					}
				case Method(_):
					final fnArgs = new Array<FunctionArg>();
					for (parameter in field.type.getFunctionParameters()) {
						final rawType = parameter.isOptional ? parameter.type.unwrapNull() : parameter.type;
						final argCt = convert(rawType);
						if (argCt == null)
							return null;
						fnArgs.push({
							name: parameter.name == null ? "" : parameter.name,
							opt: parameter.isOptional,
							type: argCt,
							value: null,
							meta: []
						});
					}
					final retType = field.type.getFunctionReturn();
					final retCt = convert(retType == null ? TyType.unknown() : retType);
					if (retCt == null)
						return null;
					FFun({
						args: fnArgs,
						ret: retCt,
						expr: null,
						params: []
					});
			};
			out.push({
				name: field.name,
				doc: null,
				access: access,
				kind: kind,
				pos: pos,
				meta: meta
			});
		}
		return TAnonymous(out);
	}
}
