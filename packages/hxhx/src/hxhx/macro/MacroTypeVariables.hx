package hxhx.macro;

import haxe.ds.ObjectMap;

/**
	Bindings of explicit Context.makeMonomorph refs during one macro call.

	Ordinary unknown types share a semantic key. Only the exact tokens we issued may
	acquire a binding. Keep alias arguments until after matching, since an alias can
	omit a parameter from its body even though a conversion supplies it.
**/
class MacroTypeVariables {
	final slots = new ObjectMap<TyType, Null<TyType>>();

	public function new() {}

	public function fresh():TyType {
		final token = TyType.unknown();
		slots.set(token, null);
		return token;
	}

	public function binding(token:TyType):Null<TyType>
		return slots.get(token);

	public function unify(actual:TyType, expected:TyType, index:TyperIndex):Bool {
		if (!MacroTypeUnify.unifies(actual, expected, index))
			return false;
		if (!slots.keys().hasNext() || (!actual.hasUnknownComponent() && !expected.hasUnknownComponent()))
			return true;
		final pending = new ObjectMap<TyType, TyType>();
		if (!collect(actual, expected, pending, index))
			return false;
		for (token in pending.keys())
			slots.set(token, pending.get(token));
		return true;
	}

	static function sameConstructor(left:TyType, right:TyType):Bool {
		final alias = right.getAliasDefinition();
		if (alias != null)
			return left.getAliasDefinition() != null && left.getAliasDefinition().getCanonicalName() == alias.getCanonicalName();
		final owner = left.getNominalIdentity();
		return owner != null && right.getNominalIdentity() != null && owner.equals(right.getNominalIdentity());
	}

	function collect(left:TyType, right:TyType, pending:ObjectMap<TyType, TyType>, index:TyperIndex):Bool {
		if (slots.exists(left) || slots.exists(right)) {
			final token = slots.exists(left) ? left : right;
			final value = token == left ? right : left;
			if (value.hasUnknownComponent())
				return value.isUnknown();
			final prior = pending.get(token);
			if (prior != null)
				return TyInferenceSolver.typeEqual(prior, value);
			pending.set(token, value);
			return true;
		}
		final target = right.getAliasDefinition();
		final source = left.getNominalIdentity();
		if (target != null && source != null) {
			final owner = index.getAbstractByFullName(source.getCanonicalName());
			if (owner != null)
				for (conversion in index.macroConversionTargets(owner)) {
					final applied = TyNominalApplication.applyType(index, owner, left, conversion);
					if (sameConstructor(applied, right))
						return collect(applied, right, pending, index);
				}
		}
		if (!sameConstructor(left, right))
			return true;
		final inputs = left.getTypeArguments();
		final outputs = right.getTypeArguments();
		if (inputs.length != outputs.length)
			return false;
		for (i in 0...inputs.length)
			if (!collect(inputs[i], outputs[i], pending, index))
				return false;
		return true;
	}
}
