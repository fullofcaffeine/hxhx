package backend.js;

typedef JsSwitchPatternBinding = {
	final name:String;
	final expr:String;
};

typedef JsSwitchPatternLowered = {
	final cond:String;
	final bindings:Array<JsSwitchPatternBinding>;
};

/**
	Shared switch-pattern lowering for js-native statement/expression emitters.

	Why
	- Statement and expression switch lowering need the same pattern semantics.
	- Keeping this in one place avoids drift while js-native coverage expands.
**/
class JsSwitchPatternLowering {
	public static function lower(pattern:HxSwitchPattern, scrutineeVar:String, ?scope:JsEmitScope):JsSwitchPatternLowered {
		return switch (pattern) {
			case PNull:
				{cond: scrutineeVar + " == null", bindings: []};
			case PWildcard:
				{cond: "true", bindings: []};
			case PBool(value):
				{cond: scrutineeVar + " === " + (value ? "true" : "false"), bindings: []};
			case PString(value):
				{cond: scrutineeVar + " === " + JsNameMangler.quoteString(value), bindings: []};
			case PInt(value):
				{cond: scrutineeVar + " === " + Std.string(value), bindings: []};
			case PFloat(text):
				{cond: scrutineeVar + " === " + text, bindings: []};
			case PEnumValue(name):
				lowerNamed(pattern, [], scrutineeVar, scope);
			case PEnumExtract(name, args):
				lowerNamed(pattern, args, scrutineeVar, scope);
			case PObject(fieldNames, fieldPatterns):
				lowerObject(fieldNames, fieldPatterns, scrutineeVar, scope);
			case PCapture(name, inner):
				final lowered = lower(inner, scrutineeVar, scope);
				final bindings = copyBindings(lowered.bindings);
				bindings.push({name: name, expr: scrutineeVar});
				{cond: lowered.cond, bindings: bindings};
			case PArray(items):
				lowerArray(items, scrutineeVar, scope);
			case PExtractor(extractorText, resultPattern):
				lowerExtractor(extractorText, resultPattern, scrutineeVar, scope);
			case PGuard(_, _) | PUnsupportedPattern(_):
				throw "JavaScript requires shared guard lowering and valid patterns";
			case PBind(name):
				{cond: "true", bindings: [{name: name, expr: scrutineeVar}]};
			case POr(patterns):
				lowerOr(patterns, scrutineeVar, scope);
		}
	}

	/** Use the selected declaration's representation; constructor spellings alone never choose a match. */
	public static function constructor(pattern:HxSwitchPattern, scope:JsEmitScope):{reference:String, parameters:Null<Array<String>>} {
		final selected = scope == null || scope.namedPatterns == null ? null : scope.namedPatterns(pattern);
		if (selected == null)
			throw "JavaScript named pattern requires its exact selected declaration";
		final count = switch pattern {
			case PEnumValue(_): 0;
			case PEnumExtract(_, children): children.length;
			case _: throw "JavaScript constructor lookup requires a named pattern";
		};
		return switch selected.getKind() {
			case Constructor(identity, name, index, arity):
				if (scope.enumDeclarations == null)
					throw "JavaScript named pattern requires its retained enum provider";
				final owner = scope.enumDeclarations(identity.getCanonicalName());
				if (owner == null || owner.enumConstructors == null || index < 0 || index >= owner.enumConstructors.length)
					throw "JavaScript pattern enum declaration differs from typing";
				final member = owner.enumConstructors[index];
				if (member.name != name
					|| member.index != index
					|| arity != count
					|| (member.parameters == null ? 0 : member.parameters.length) != arity)
					throw "JavaScript pattern constructor differs from typing";
				{reference: owner.reference + JsNameMangler.propertySuffix(name), parameters: member.parameters};
			case _: throw "JavaScript constructor lookup requires an ordinary enum";
		};
	}

	/** Constants use their selected literal; ordinary enums use the admitted constructor representation. */
	static function lowerNamed(pattern:HxSwitchPattern, args:Array<HxSwitchPattern>, scrutineeVar:String, scope:Null<JsEmitScope>):JsSwitchPatternLowered {
		final selected = scope == null || scope.namedPatterns == null ? null : scope.namedPatterns(pattern);
		if (selected == null)
			throw "JavaScript named pattern requires its exact selected declaration";
		return switch selected.getKind() {
			case Constant(field):
				if (args.length != 0)
					throw "constant pattern cannot have payload patterns";
				switch field.getConstant().getKind() {
					case NullValue: {cond: scrutineeVar + " == null", bindings: []};
					case BoolValue(value): {cond: scrutineeVar + " === " + (value ? "true" : "false"), bindings: []};
					case IntValue(value): {cond: scrutineeVar + " === " + Std.string(value), bindings: []};
					case FloatValue(text): {cond: scrutineeVar + " === " + text, bindings: []};
					case StringValue(value): {cond: scrutineeVar + " === " + JsNameMangler.quoteString(value), bindings: []};
					case _: throw "named constant pattern requires a resolved value";
				}
			case Constructor(identity, name, index, arity):
				final member = constructor(pattern, scope);
				if (member.parameters == null) {
					{cond: scrutineeVar + " === " + member.reference, bindings: []};
				} else {
					lowerEnumExtract(member.reference, member.parameters, args, scrutineeVar, scope);
				}
		};
	}

	static function lowerEnumExtract(reference:String, parameters:Array<String>, args:Array<HxSwitchPattern>, scrutineeVar:String,
			scope:JsEmitScope):JsSwitchPatternLowered {
		final conds = [
			scrutineeVar + " != null",
			"$hx_enum_constructor(" + scrutineeVar + ") === " + reference
		];
		final bindings = new Array<JsSwitchPatternBinding>();
		if (args != null) {
			for (i in 0...args.length) {
				final paramExpr = scrutineeVar + JsNameMangler.propertySuffix(parameters[i]);
				final lowered = lower(args[i], paramExpr, scope);
				if (lowered.cond != "true")
					conds.push("(" + lowered.cond + ")");
				for (binding in lowered.bindings)
					bindings.push(binding);
			}
		}
		return {cond: conds.join(" && "), bindings: bindings};
	}

	static function lowerObject(fieldNames:Array<String>, fieldPatterns:Array<HxSwitchPattern>, scrutineeVar:String,
			scope:Null<JsEmitScope>):JsSwitchPatternLowered {
		final conds = [scrutineeVar + " != null", "typeof " + scrutineeVar + " === \"object\""];
		final bindings = new Array<JsSwitchPatternBinding>();
		if (fieldNames != null && fieldPatterns != null) {
			final count = fieldNames.length < fieldPatterns.length ? fieldNames.length : fieldPatterns.length;
			for (i in 0...count) {
				final fieldExpr = scrutineeVar + "." + JsNameMangler.identifier(fieldNames[i]);
				final lowered = lower(fieldPatterns[i], fieldExpr, scope);
				if (lowered.cond != "true")
					conds.push("(" + lowered.cond + ")");
				for (binding in lowered.bindings)
					bindings.push(binding);
			}
		}
		return {cond: conds.join(" && "), bindings: bindings};
	}

	static function lowerArray(items:Array<HxSwitchPattern>, scrutineeVar:String, scope:Null<JsEmitScope>):JsSwitchPatternLowered {
		final count = items == null ? 0 : items.length;
		final conds = ["Array.isArray(" + scrutineeVar + ")", scrutineeVar + ".length === " + count];
		final bindings = new Array<JsSwitchPatternBinding>();
		if (items != null) {
			for (i in 0...items.length) {
				final itemExpr = scrutineeVar + "[" + i + "]";
				final lowered = lower(items[i], itemExpr, scope);
				if (lowered.cond != "true")
					conds.push("(" + lowered.cond + ")");
				for (binding in lowered.bindings)
					bindings.push(binding);
			}
		}
		return {cond: conds.join(" && "), bindings: bindings};
	}

	static function lowerOr(patterns:Array<HxSwitchPattern>, scrutineeVar:String, scope:Null<JsEmitScope>):JsSwitchPatternLowered {
		final flat = new Array<HxSwitchPattern>();
		flattenOrPatterns(patterns, flat);
		if (flat.length == 0)
			return {cond: "false", bindings: []};
		final branches = new Array<JsSwitchPatternLowered>();
		final parts = new Array<String>();
		var stopCond = false;
		for (p in flat) {
			final lowered = lower(p, scrutineeVar, scope);
			branches.push(lowered);
			if (!stopCond) {
				if (lowered.cond == "true") {
					parts.push(parts.length == 0 ? "true" : "(true)");
					stopCond = true;
				} else if (lowered.cond != "false") {
					parts.push("(" + lowered.cond + ")");
				}
			}
		}
		final cond = if (parts.length == 0) "false" else if (parts.length == 1 && parts[0] == "true") "true" else parts.join(" || ");
		return {cond: cond, bindings: mergeCommonBindings(branches)};
	}

	static function flattenOrPatterns(patterns:Array<HxSwitchPattern>, out:Array<HxSwitchPattern>):Void {
		if (patterns == null)
			return;
		for (pattern in patterns) {
			switch (pattern) {
				case POr(nested):
					flattenOrPatterns(nested, out);
				case _:
					out.push(pattern);
			}
		}
	}

	static function lowerExtractor(extractorText:String, resultPattern:HxSwitchPattern, scrutineeVar:String, scope:Null<JsEmitScope>):JsSwitchPatternLowered {
		final trimmed = extractorText == null ? "" : StringTools.trim(extractorText);
		final applied = switch (trimmed) {
			case "Std.parseInt(_)":
				JsIntegerParsing.call(scrutineeVar);
			case "_.slice(0, 1)" | "_.slice(0,1)":
				scrutineeVar + ".slice(0, 1)";
			case _:
				throw "[js-native:unsupported_expr] kind=PExtractor detail=" + (trimmed.length > 0 ? trimmed : "<empty>");
		};
		return lower(resultPattern, applied, scope);
	}

	static function mergeCommonBindings(branches:Array<JsSwitchPatternLowered>):Array<JsSwitchPatternBinding> {
		if (branches == null || branches.length == 0)
			return [];
		if (branches.length == 1)
			return copyBindings(branches[0].bindings);
		final first = branches[0].bindings;
		if (first == null || first.length == 0)
			return [];

		final firstOrder = new Array<String>();
		final branchMaps = new Array<haxe.ds.StringMap<String>>();
		for (i in 0...branches.length) {
			final bindings = branches[i].bindings;
			if (bindings == null || bindings.length != first.length)
				return [];
			final map = new haxe.ds.StringMap<String>();
			for (binding in bindings) {
				if (map.exists(binding.name))
					return [];
				map.set(binding.name, binding.expr);
				if (i == 0)
					firstOrder.push(binding.name);
			}
			branchMaps.push(map);
		}

		for (name in firstOrder) {
			for (i in 1...branchMaps.length) {
				if (!branchMaps[i].exists(name))
					return [];
			}
		}

		final out = new Array<JsSwitchPatternBinding>();
		for (name in firstOrder) {
			final reachable = new Array<{final cond:String; final expr:String;}>();
			for (i in 0...branches.length) {
				final branchCond = branches[i].cond;
				if (branchCond == "false")
					continue;
				final branchExpr = branchMaps[i].get(name);
				if (branchExpr == null)
					return [];
				reachable.push({cond: branchCond, expr: branchExpr});
				if (branchCond == "true")
					break;
			}
			if (reachable.length == 0) {
				final fallbackExpr = branchMaps[0].get(name);
				if (fallbackExpr == null)
					return [];
				out.push({name: name, expr: fallbackExpr});
				continue;
			}
			var expr = reachable[reachable.length - 1].expr;
			var idx = reachable.length - 2;
			while (idx >= 0) {
				final entry = reachable[idx];
				if (entry.expr != expr)
					expr = "((" + entry.cond + ") ? (" + entry.expr + ") : (" + expr + "))";
				idx--;
			}
			out.push({name: name, expr: expr});
		}
		return out;
	}

	static function copyBindings(bindings:Array<JsSwitchPatternBinding>):Array<JsSwitchPatternBinding> {
		final out = new Array<JsSwitchPatternBinding>();
		if (bindings != null) {
			for (binding in bindings)
				out.push({name: binding.name, expr: binding.expr});
		}
		return out;
	}
}
