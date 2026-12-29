package hxhx.macro;

/**
	Upstream's type printer, `s_type` (Haxe 4.3.7 `src/core/tPrinting.ml`, lines 31-110), for a
	project macro's `TypeTools.toString` (the `type.toString` request).

	Why
	- Upstream's `TypeTools.toString` asks its macro interpreter for `s_type`. A plugin has no
	  interpreter, so the compiler prints the type for it, as upstream's compiler does.

	What
	- The type is one the plugin holds: `MacroTypeServices.importType` rebuilt it from the handles
	  the compiler sent. Each case below prints what `MacroTypeServices.writeType` sends for that
	  type, in the same order, so the text is upstream's text for the plugin's `haxe.macro.Type`.
	- Paths are upstream's `s_type_path` of the declaration's path: the package and the name. A
	  private type's path has its module as `_Module` before the name, as upstream makes it.
	- An open type (a monomorph) is `Unknown<n>`, numbered by first appearance in one call.
	- Functions print as upstream's: `() -> Int`, `Int -> Void`, `(a : Int, ?b : Null<Int>) -> Int`.
	  An argument that is a function or `Void` goes in parentheses, and so does a function result
	  (`s_fun`).
	- A structure lists its fields in descending name order, the order of upstream's map fold:
	  `{ b : String, a : Int }`.
	- Known gap: a typedef that the typer already followed prints its target (`Real` as `Float`).
**/
class MacroTypeText {
	final index:TyperIndex;
	final lookupNominal:String->Null<TyNominalInfo>;
	final followedStatics:Null<haxe.ds.ObjectMap<TyType, Int>>;
	final monomorphs:Array<TyType> = [];

	function new(index:TyperIndex, ?lookupNominal:String->Null<TyNominalInfo>, ?followedStatics:haxe.ds.ObjectMap<TyType, Int>) {
		this.index = index;
		this.followedStatics = followedStatics;
		this.lookupNominal = lookupNominal != null ? lookupNominal : name -> index.getByFullName(name);
	}

	/** Upstream's text for `type`; a type hxhx cannot describe to a macro is `MacroTypeUnsupported`. */
	public static function print(type:TyType, index:TyperIndex, ?lookupNominal:String->Null<TyNominalInfo>,
			?followedStatics:haxe.ds.ObjectMap<TyType, Int>):String
		return new MacroTypeText(index, lookupNominal, followedStatics).show(type);

	function show(type:TyType):String {
		if (type.isNullable())
			return "Null<" + show(type.unwrapNull()) + ">";
		final alias = type.getAliasDefinition();
		if (alias != null)
			return path(alias.getDeclaration().getModulePath(), alias.getDeclaration().getShortName(),
				alias.getDeclaration().getVisibility() == HxVisibility.Private)
				+ parameters(type.getTypeArguments());
		if (type.isDynamic()) {
			final arguments = type.getTypeArguments();
			return arguments.length == 1 ? "Dynamic<" + show(arguments[0]) + ">" : "Dynamic";
		}
		if (type.isAbstractMeta() && followedStatics != null && followedStatics.exists(type))
			return "{ AbstractStatics " + show(type.getTypeArguments()[0]) + " }";
		if (type.isAbstractMeta())
			return "Abstract" + parameters(type.getTypeArguments());
		if (type.isPrimitive())
			return type.getDisplay();
		final identity = type.getNominalIdentity();
		if (identity != null) {
			final info = lookupNominal(identity.getCanonicalName());
			if (info == null)
				throw new MacroTypeUnsupported("the type `" + type.getDisplay() + "` has no declaration in this compilation");
			return path(info.getModulePath(), info.getShortName(), info.getVisibility() == HxVisibility.Private) + parameters(type.getTypeArguments());
		}
		if (type.isFunction())
			return functionText(type);
		if (type.isAnonymous())
			return structure(type);
		if (type.isTypeParameter()) {
			final parameter = type.getTypeParameterIdentity();
			if (parameter == null)
				return type.getDisplay();
			final scope = parameter.getScopeIdentity();
			if (StringTools.startsWith(scope, "method:")) {
				final parts = scope.substr("method:".length).split("#");
				final methodName = parts.length > 2 ? parts[2] : "";
				if (methodName.length > 0)
					return methodName + "." + parameter.getName();
			}
			return parameter.getName();
		}
		if (type.isConstExpr())
			return type.getConstExprLiteral();
		if (type.isUnknown() || type.isNullLiteral() || type.isOpenValue())
			return monomorph(type);
		throw new MacroTypeUnsupported("the type `" + type.getDisplay() + "` cannot be described to a macro in hxhx yet");
	}

	/** `s_type_path`: `pack.Name`, with `_Module` before a private type's name. */
	static function path(modulePath:String, name:String, isPrivate:Bool):String {
		final segments = modulePath.split(".");
		final moduleName = segments.pop();
		if (isPrivate)
			segments.push("_" + moduleName);
		segments.push(name);
		return segments.join(".");
	}

	function parameters(types:Array<TyType>):String {
		if (types.length == 0)
			return "";
		return "<" + [for (type in types) show(type)].join(", ") + ">";
	}

	function functionText(type:TyType):String {
		final result = type.getFunctionReturn();
		final shownResult = argumentOrResult(result == null ? TyType.unknown() : result, false);
		final parameters = type.getFunctionParameters();
		if (parameters.length == 0)
			return "() -> " + shownResult;
		final parts = new Array<String>();
		for (parameter in parameters) {
			final sent:TyType = TyFunctionParameter.macroType(parameter);
			final name = parameter.name == null ? "" : parameter.name;
			parts.push((parameter.isOptional ? "?" : "") + (name.length == 0 ? "" : name + " : ") + argumentOrResult(sent, true));
		}
		final unnamedSingle = parameters.length == 1 && (parameters[0].name == null || parameters[0].name.length == 0);
		return (unnamedSingle ? parts[0] : "(" + parts.join(", ") + ")") + " -> " + shownResult;
	}

	/** `s_fun`: a function, or `Void` in argument position, goes in parentheses. */
	function argumentOrResult(type:TyType, isArgument:Bool):String {
		final shown = show(type);
		if (type.isNullable())
			return shown;
		if (type.getAliasDefinition() == null && type.isFunction())
			return "(" + shown + ")";
		if (isArgument && type.isPrimitive() && type.getDisplay() == "Void")
			return "(" + shown + ")";
		return shown;
	}

	function structure(type:TyType):String {
		final fields = type.getAnonymousFields().copy();
		fields.sort((left, right) -> left.name < right.name ? 1 : left.name > right.name ? -1 : 0);
		final parts = new Array<String>();
		for (field in fields) {
			// `MacroTypeServices.anonymousField` sends an optional field as `Null<T>`.
			final sent = field.isOptional && !field.type.isNullable() ? TyType.nullable(field.type) : field.type;
			parts.push((field.isOptional ? " ?" : " ") + field.name + " : " + show(sent));
		}
		return "{" + parts.join(",") + " }";
	}

	function monomorph(type:TyType):String {
		var position = monomorphs.indexOf(type);
		if (position < 0) {
			monomorphs.push(type);
			position = monomorphs.length - 1;
		}
		return "Unknown<" + position + ">";
	}
}
