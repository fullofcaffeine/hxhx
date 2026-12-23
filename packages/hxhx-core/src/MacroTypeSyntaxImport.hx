import HxTypeSyntax.HxTypeSyntaxArgument;
import HxTypeSyntax.HxTypeSyntaxField;
import HxTypeSyntax.HxTypeSyntaxFieldKind;
import HxTypeSyntax.HxTypeSyntaxParameter;
import haxe.macro.Expr;

/**
	Convert public macro type syntax (`haxe.macro.Expr.TypeParamDecl` and `ComplexType`) into
	parser `HxTypeSyntax` nodes for `MacroSyntaxImport`.

	Why
	- Local generic functions such as `function ref<T>(x:T):{v:T}` and
	  `function show<T:String>(x:T):T` store their written type parameters in
	  `HxSourceFunctionGenerics` (`Array<HxTypeSyntaxParameter>`).
	- When a `@:build` macro (such as `utest`'s `TestBuilder`) or an expression macro returns a
	  local function with `Function.params`, `MacroSyntaxImport` must rebuild those structured
	  `HxTypeSyntaxParameter` declarations directly without round-tripping through source text.

	What
	- `typeParameters`: converts `Array<TypeParamDecl>` (names, constraints, default types, and
	  metadata entries) into `Array<HxTypeSyntaxParameter>`.
	- `complexType`: converts `TPath`, `TParent`, `TIntersection`, `TFunction`, `TAnonymous`, and
	  `TExtend` into `HxTypeSyntax`, failing closed with `macro syntax import:` errors on
	  unsupported or malformed shapes (such as nested type parameters, rooted `::` segments,
	  expression type parameters, or standalone optional/named types).
**/
class MacroTypeSyntaxImport {
	/**
		Convert macro `TypeParamDecl` entries on a local function into parser
		`HxTypeSyntaxParameter` nodes.
	**/
	public static function typeParameters(params:Array<TypeParamDecl>, formatMeta:MetadataEntry->String,
			ownerLabel:String = "a local function"):Array<HxTypeSyntaxParameter> {
		final out = new Array<HxTypeSyntaxParameter>();
		final unknownPos = HxPos.unknown();
		for (param in params) {
			if (param == null || param.name == null || StringTools.trim(param.name).length == 0)
				throw failure("a type parameter on " + ownerLabel + " has no name");
			final name = requireIdentifier(param.name);
			final label = "type parameter `" + name + "` on " + ownerLabel;
			if (param.params != null && param.params.length != 0)
				throw failure("nested type parameters on " + label + " are not imported yet");
			final constraints = new Array<HxTypeSyntax>();
			if (param.constraints != null) {
				for (constraint in param.constraints) {
					if (constraint == null)
						throw failure("a constraint on " + label + " is missing");
					constraints.push(complexType(constraint, formatMeta, "a constraint on " + label));
				}
			}
			final defaultType = param.defaultType == null ? null : complexType(param.defaultType, formatMeta, "the default type of " + label);
			final metadata = formatMetadataList(param.meta, formatMeta);
			out.push({
				name: name,
				constraints: constraints,
				defaultType: defaultType,
				metadata: metadata,
				pos: unknownPos,
				endPos: unknownPos
			});
		}
		return out;
	}

	/** Convert one macro `ComplexType` into an `HxTypeSyntax` node. */
	public static function complexType(type:Null<ComplexType>, formatMeta:MetadataEntry->String, what:String):HxTypeSyntax {
		if (type == null)
			throw failure(what + " is missing");
		final written:ComplexType = type;
		final unknownPos = HxPos.unknown();
		return switch written {
			case TPath(path):
				typePathSyntax(path, formatMeta, what);
			case TParent(inner):
				new HxTypeSyntax(GroupedType(complexType(inner, formatMeta, what)), unknownPos, unknownPos);
			case TIntersection(members):
				if (members == null || members.length == 0)
					throw failure(what + " has an empty intersection type");
				new HxTypeSyntax(IntersectionType([for (member in members) complexType(member, formatMeta, what)]), unknownPos, unknownPos);
			case TFunction(args, ret):
				final rawArgs = args == null ? [] : args;
				final syntaxArgs = [
					for (index in 0...rawArgs.length)
						functionArgSyntax(rawArgs[index], rawArgs.length == 1, formatMeta, what)
				];
				new HxTypeSyntax(FunctionType(syntaxArgs, complexType(ret, formatMeta, what)), unknownPos, unknownPos);
			case TAnonymous(fields):
				final rawFields = fields == null ? [] : fields;
				new HxTypeSyntax(AnonymousType([for (field in rawFields) structureFieldSyntax(field, formatMeta, what)], []), unknownPos, unknownPos);
			case TExtend(paths, fields):
				final rawPaths = paths == null ? [] : paths;
				final rawFields = fields == null ? [] : fields;
				new HxTypeSyntax(AnonymousType([for (field in rawFields) structureFieldSyntax(field, formatMeta, what)],
					[for (path in rawPaths) typePathSyntax(path, formatMeta, what)]),
					unknownPos, unknownPos);
			case TOptional(_) | TNamed(_, _):
				throw failure("standalone optional or named type in " + what + " is not imported yet");
		};
	}

	static function typePathSyntax(path:Null<TypePath>, formatMeta:MetadataEntry->String, what:String):HxTypeSyntax {
		if (path == null || path.name == null || path.name.length == 0)
			throw failure(what + " has a type path with no name");
		final segments = new Array<String>();
		if (path.pack != null)
			for (segment in path.pack)
				segments.push(requireIdentifier(segment));
		segments.push(requireIdentifier(path.name));
		if (path.sub != null)
			segments.push(requireIdentifier(path.sub));
		final args = new Array<HxTypeSyntax>();
		if (path.params != null) {
			for (param in path.params) {
				if (param == null)
					throw failure("a type argument in " + what + " is missing");
				final writtenParam:TypeParam = param;
				switch writtenParam {
					case TPType(inner):
						args.push(complexType(inner, formatMeta, what));
					case TPExpr(_):
						throw failure("expression type parameters in " + what + " are not imported yet");
				}
			}
		}
		final unknownPos = HxPos.unknown();
		return new HxTypeSyntax(TypePath(segments, args), unknownPos, unknownPos);
	}

	static function functionArgSyntax(arg:Null<ComplexType>, singleArg:Bool, formatMeta:MetadataEntry->String, what:String):HxTypeSyntaxArgument {
		if (arg == null)
			throw failure("a function argument type in " + what + " is missing");
		var current:ComplexType = arg;
		// `HxMacroTypeSyntax.convert` wraps a single optional or rest component in `TParent`.
		if (singleArg) {
			switch current {
				case TParent(inner) if (inner != null && isGroupedFunctionArg(inner)):
					current = inner;
				case _:
			}
		}
		var isOptional = false;
		var argName:Null<String> = null;
		var unwrapping = true;
		while (unwrapping) {
			switch current {
				case TOptional(inner):
					if (inner == null)
						throw failure("an optional function argument type in " + what + " is missing");
					isOptional = true;
					current = inner;
				case TNamed(name, inner):
					if (inner == null)
						throw failure("a named function argument type in " + what + " is missing");
					argName = requireIdentifier(name);
					current = inner;
				case _:
					unwrapping = false;
			}
		}
		final rest = restElement(current);
		final isRest = rest != null && !isOptional;
		final elementType:ComplexType = isRest ? (isMonoPlaceholder(rest) ? dynamicType() : rest) : current;
		final unknownPos = HxPos.unknown();
		return {
			name: argName,
			type: complexType(elementType, formatMeta, what),
			isOptional: isOptional,
			isRest: isRest,
			metadata: [],
			pos: unknownPos,
			endPos: unknownPos
		};
	}

	static function isGroupedFunctionArg(inner:ComplexType):Bool {
		return switch inner {
			case TOptional(_): true;
			case _: restElement(inner) != null;
		};
	}

	static function structureFieldSyntax(field:Null<Field>, formatMeta:MetadataEntry->String, what:String):HxTypeSyntaxField {
		if (field == null || field.name == null || field.name.length == 0 || field.kind == null)
			throw failure("an anonymous structure field in " + what + " is incomplete");
		final fieldLabel = "structure field `" + field.name + "` in " + what;
		var isOptional = false;
		final metadata = new Array<String>();
		if (field.meta != null) {
			for (entry in field.meta) {
				if (entry == null)
					throw failure("metadata on " + fieldLabel + " contains a missing entry");
				if (entry.name == ":optional" && (entry.params == null || entry.params.length == 0))
					isOptional = true;
				else
					metadata.push(formatMeta(entry));
			}
		}
		var visibility = HxVisibility.Public;
		var isVisibilityExplicit = false;
		var isFinal = false;
		if (field.access != null) {
			for (entry in field.access) {
				if (entry == null)
					throw failure(fieldLabel + " has a missing access modifier");
				final writtenAccess:Access = entry;
				switch writtenAccess {
					case APublic:
						visibility = HxVisibility.Public;
						isVisibilityExplicit = true;
					case APrivate:
						visibility = HxVisibility.Private;
						isVisibilityExplicit = true;
					case AFinal:
						isFinal = true;
					case _:
						throw failure("access modifier " + Std.string(writtenAccess) + " on " + fieldLabel + " is not imported yet");
				}
			}
		}
		final unknownPos = HxPos.unknown();
		final writtenKind:FieldType = field.kind;
		final kind:HxTypeSyntaxFieldKind = switch writtenKind {
			case FVar(type, null) if (type != null):
				Variable(complexType(type, formatMeta, fieldLabel), isFinal, "", "");
			case FProp("default", "never", type, null) if (type != null && isFinal):
				Variable(complexType(type, formatMeta, fieldLabel), true, "", "");
			case FProp(get, set, type, null) if (type != null && !isFinal && get != null && set != null):
				Variable(complexType(type, formatMeta, fieldLabel), false, get, set);
			case FFun(fn) if (fn != null && fn.expr == null && fn.ret != null && !isFinal):
				final binders = fn.params == null ? [] : typeParameters(fn.params, formatMeta, fieldLabel);
				final rawArgs = fn.args == null ? [] : fn.args;
				final args = new Array<HxTypeSyntaxArgument>();
				for (argument in rawArgs) {
					if (argument == null || argument.name == null || StringTools.trim(argument.name).length == 0)
						throw failure("an argument of " + fieldLabel + " has no name");
					if (argument.value != null)
						throw failure("a default value on an argument of " + fieldLabel + " is not imported yet");
					if (argument.type == null)
						throw failure("argument `" + argument.name + "` of " + fieldLabel + " has no type");
					final rest = restElement(argument.type);
					final isRest = rest != null && argument.opt != true;
					final argType:ComplexType = isRest ? (isMonoPlaceholder(rest) ? dynamicType() : rest) : argument.type;
					args.push({
						name: requireIdentifier(argument.name),
						type: complexType(argType, formatMeta, fieldLabel),
						isOptional: !isRest && argument.opt == true,
						isRest: isRest,
						metadata: formatMetadataList(argument.meta, formatMeta),
						pos: unknownPos,
						endPos: unknownPos
					});
				}
				Method(binders, args, complexType(fn.ret, formatMeta, fieldLabel));
			case _:
				throw failure(fieldLabel + " is not a typed variable, property, or method declaration");
		};
		return {
			name: requireIdentifier(field.name),
			kind: kind,
			isOptional: isOptional,
			visibility: visibility,
			isVisibilityExplicit: isVisibilityExplicit,
			metadata: metadata,
			pos: unknownPos,
			endPos: unknownPos
		};
	}

	static function formatMetadataList(entries:Null<Metadata>, formatMeta:MetadataEntry->String):Array<String> {
		final out = new Array<String>();
		if (entries != null) {
			for (entry in entries)
				out.push(formatMeta(entry));
		}
		return out;
	}

	/** Extract `T` when `type` is `haxe.Rest<T>`, else `null`. */
	static function restElement(type:Null<ComplexType>):Null<ComplexType> {
		if (type == null)
			return null;
		final written:ComplexType = type;
		final path = switch written {
			case TPath(value): value;
			case _: return null;
		};
		if (path == null)
			return null;
		final pack = path.pack;
		final params = path.params;
		if (path.name != "Rest" || path.sub != null || pack == null || pack.length != 1 || pack[0] != "haxe" || params == null || params.length != 1
			|| params[0] == null)
			return null;
		final firstParam:TypeParam = params[0];
		return switch firstParam {
			case TPType(element): element;
			case TPExpr(_): null;
		};
	}

	/** Whether `type` is upstream Haxe 4.3.7's `ct_mono` placeholder (`$._hx_mono`). */
	public static function isMonoPlaceholder(type:Null<ComplexType>):Bool {
		if (type == null)
			return false;
		final written:ComplexType = type;
		final path = switch written {
			case TPath(value): value;
			case _: return false;
		};
		if (path == null || path.sub != null)
			return false;
		final pack = path.pack;
		final params = path.params;
		return path.name == "_hx_mono" && pack != null && pack.length == 1 && pack[0] == "$" && (params == null || params.length == 0);
	}

	static function dynamicType():ComplexType
		return TPath({pack: [], name: "Dynamic", params: []});

	static function requireIdentifier(name:String):String {
		if (HxRootedPath.isRooted(name))
			throw failure("`" + name + "` is not a valid identifier");
		return name;
	}

	static function failure(message:String):String
		return StringTools.startsWith(message, "macro syntax import:") ? message : "macro syntax import: " + message;
}
