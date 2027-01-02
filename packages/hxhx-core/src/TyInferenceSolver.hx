import TyInferenceTerm.TyInferenceVariable;
import TyInferenceTerm.TyInferenceVariableKind;

/** A read-only declaration lookup projects existing owner terms; it must not allocate inference variables. */
typedef TyInferenceMemberResolver = (TyInferenceTerm, String) -> Null<TyInferenceTerm>;

/**
	Solve generic and omitted-input constraints without mutating published semantic types.
	Each candidate gets a fork. Successful unification is atomic, and committing a
	stale or unrelated candidate fails instead of discarding another constraint.
	Exact unification does not decide implicit conversions or overload preference.
 */
class TyInferenceSolver {
	final owner:String;
	var variables:Array<TyInferenceVariable> = [];
	var solutions:Array<Null<TyInferenceTerm>> = [];
	var dynamicUses:Array<Bool> = [];

	/** A constructor type argument's declared bound, used at seal only while the argument is still unsolved. */
	var boundDefaults:Array<Null<TyType>> = [];

	var fieldRequirements:Array<Array<{final name:String; final term:TyInferenceTerm; final writable:Bool;}>> = [];
	var parent:Null<TyInferenceSolver> = null;
	var baseRevision:Int = 0;
	var revision:Int = 0;

	/** Monotonic revision incremented only when an existing variable is bound, constrained, given a field/Dynamic requirement, or sealed. */
	var bindingRevision:Int = 0;

	var sealed:Bool = false;

	/**
		Only `typeEqual` sets this. Exact unification otherwise keeps nullable wrappers, because an
		inferred binding decides storage; `typeEqual` compares complete types the way Haxe 4.3.7
		`type_eq` does, following `Null` on either side outside null safety.
	 */
	var followsNull:Bool = false;

	/**
		Whether two complete types are equal as Haxe 4.3.7 `type_eq` compares them: `Null` is
		followed on either side, and structure fields compare by type, not by optionality. This
		binds nothing; inference keeps using `constrain`.
	 */
	public static function typeEqual(left:TyType, right:TyType):Bool {
		if (left.hasUnknownComponent() || right.hasUnknownComponent())
			return false;
		final solver = new TyInferenceSolver("type-equality");
		solver.followsNull = true;
		return solver.constrain(fromType(left), fromType(right));
	}

	public function new(owner:String) {
		if (owner == null || owner.length == 0)
			throw "inference requires an owning executable";
		this.owner = owner;
	}

	function requireMutable():Void {
		if (sealed)
			throw "inference owner is already sealed";
	}

	public function isSealed():Bool
		return sealed;

	/** Monotonic revision incremented only when existing variable bindings or requirements actually change. */
	public function getBindingRevision():Int
		return bindingRevision;

	/** Only a sealed, solver-owned omitted input or open function result can justify a Dynamic value conversion while staying unresolved. */
	public function isUnresolvedInput(term:TyInferenceTerm):Bool {
		assertOwned(term);
		if (!sealed)
			return false;
		return hasOmittedInputOrigin(term) || hasOpenFunctionResultOrigin(term);
	}

	/** Candidate selection may plan a Dynamic conversion from this origin without solving or finalizing the input. */
	public function hasOmittedInputOrigin(term:TyInferenceTerm):Bool {
		assertOwned(term);
		return switch follow(term) {
			case Variable(identity): identity.kind == OmittedInput && preview(term).isUnknown();
			case _: false;
		};
	}

	/** An open function-return monomorph (`()->?`) may cross into a Dynamic consumer without locking the callable's return type. */
	public function hasOpenFunctionResultOrigin(term:TyInferenceTerm):Bool {
		assertOwned(term);
		return switch follow(term) {
			case Variable(identity): identity.kind == OpenFunctionResult && preview(term).isUnknown();
			case _: false;
		};
	}

	/** Allocate one distinct omitted argument; spelling and nominal owner do not merge it. */
	public function fresh():TyInferenceTerm {
		return allocate(null);
	}

	/** Empty array elements accept later constraints and default only still-unconstrained elements at seal. */
	public function freshEmptyArrayElement():TyInferenceTerm {
		final term = allocate(null);
		// The empty literal supplies no element evidence. Reuse the deferred
		// fallback mechanism so an unused array can still have a concrete carrier.
		visitDynamicUse(term, false);
		return term;
	}

	/**
		A constructed class's omitted type argument (`new Foo()`). Any constraint from the body binds it;
		only an argument still unsolved at seal takes its declared bound, or Dynamic without one, where
		upstream Haxe 4.3.7 keeps a monomorph (haxe_ocaml-6a7w5).
	**/
	public function freshConstructorArgument(bound:Null<TyType>):TyInferenceTerm {
		final term = allocate(null);
		switch term {
			case Variable(identity):
				if (bound == null)
					visitDynamicUse(term, false);
				else
					boundDefaults[identity.ordinal] = bound;
			case _:
		}
		return term;
	}

	/** A `null` literal's `Null<?>` content accepts later constraints and defaults to Dynamic at seal, like an empty array element. */
	public function freshNullLiteralValue():TyInferenceTerm {
		final term = allocate(null);
		visitDynamicUse(term, false);
		return term;
	}

	/** An unconstrained use erases only at seal; later result contexts can still choose its instance argument. */
	public function freshClassValueArgument():TyInferenceTerm {
		final term = allocate(null);
		visitDynamicUse(term, false);
		return term;
	}

	/** Only a known method binder may remain open; constructors and ordinary solver variables require concrete solutions. */
	public function freshMethodParameter(parameter:TyTypeParameterId):TyInferenceTerm {
		return allocate(new TyOpenMethodParameterId(owner, variables.length, parameter));
	}

	/** Reuse a checked declaration's open identity when a caller adds constraints. */
	public function reopenParameter(identity:TyOpenMethodParameterId):TyInferenceTerm {
		for (variable in variables)
			if (variable.openMethodParameter != null && variable.openMethodParameter.getCanonicalKey() == identity.getCanonicalKey())
				return Variable(variable);
		return allocate(identity);
	}

	/** An omitted input may stay unknown; this is missing evidence, never an inferred Dynamic value. */
	public function freshOmittedParameter():TyInferenceTerm {
		return allocate(null, OmittedInput);
	}

	/** An explicitly untyped result accepts later constraints; unused results retain Unknown rather than guessed Dynamic. */
	/** A method's calls to itself share this result while its body chooses it; unused, it stays open. */
	public function freshSelfCallResult():TyInferenceTerm {
		return allocate(null, SelfCallResult);
	}

	/**
		A local function's unannotated result monomorph when its returns are all `Dynamic` or recursive.
		Haxe 4.3.7 unifies `Dynamic` with a function's return monomorph without binding it, so the
		callable stays `(...)->?` until a concrete destination binds it; an explicit `Dynamic` boundary
		still supplies a runtime carrier via `observeDynamicUse`.
	**/
	public function freshOpenFunctionResult():TyInferenceTerm {
		return allocate(null, OpenFunctionResult);
	}

	/**
		Whether every remaining unsolved variable inside `term` is an open function result
		(`OpenFunctionResult`), with no unresolved `Known` parts or other open variables.
		This lets method-body result caching distinguish a settled `()->?` return from an
		incomplete expression or unresolved cycle.
	**/
	public function hasOnlyOpenFunctionResultUnknowns(term:TyInferenceTerm):Bool {
		assertOwned(term);
		function check(current:TyInferenceTerm):Bool {
			return switch follow(current) {
				case Variable(identity):
					if (fieldRequirements[identity.ordinal].length > 0) false; else identity.kind == OpenFunctionResult;
				case Known(type): !type.hasUnknownComponent();
				case Nominal(_, arguments) | Alias(_, arguments):
					for (argument in arguments)
						if (!check(argument))
							return false;
					true;
				case Nullable(inner): check(inner);
				case Function(arguments, result, _):
					for (argument in arguments)
						if (!check(argument))
							return false;
					check(result);
				case Structure(fields, _):
					for (field in fields)
						if (!check(field))
							return false;
					true;
			};
		}
		return check(term);
	}

	/**
		A fresh variable with an unbound variable's origin and deferred Dynamic fallback, for a
		type placed inside it (`Null<fresh>` from `value == null`). An untyped result such as
		`var e = a.__enum__; if (e == null)` (js Type.enumEq) may then stay unsolved, as before.
	 */
	public function freshWithOrigin(term:TyInferenceTerm):TyInferenceTerm {
		assertOwned(term);
		return switch follow(term) {
			case Variable(identity):
				// Wrapping a method variable in Null moves its publication identity
				// to the still-open content. The outer variable now holds the wrapper.
				final inner = allocate(identity.openMethodParameter, identity.kind);
				if (dynamicUses[identity.ordinal])
					visitDynamicUse(inner, false);
				inner;
			case _: fresh();
		};
	}

	public function freshUntypedResult():TyInferenceTerm {
		return allocate(null, UntypedResult);
	}

	/** A hint-free cast owns its result constraints independently of its checked operand. */
	public function freshUncheckedCastResult():TyInferenceTerm {
		return allocate(null, UncheckedCastResult);
	}

	/** Only authored cast results and their projected fields may infer a new callable shape. */
	public function isUncheckedCastResult(term:TyInferenceTerm):Bool {
		assertOwned(term);
		return switch term {
			case Variable(identity): identity.kind == UncheckedCastResult;
			case _: false;
		};
	}

	/** Only untyped or hint-free cast results may acquire a callable shape; ordinary unknown inputs remain unproved. */
	public function isInferredCallableResult(term:TyInferenceTerm):Bool {
		assertOwned(term);
		return switch term {
			case Variable(identity): identity.kind == UncheckedCastResult || identity.kind == UntypedResult;
			case _: false;
		};
	}

	/** A call through a solved or inferred callable shares the callable's result variable. */
	public function inferredCallResult(term:TyInferenceTerm):Null<TyInferenceTerm> {
		return switch follow(term) {
			case Function(_, result, _): result;
			case _: null;
		};
	}

	/** Keep shared input and result variables when a variable or container slot resolves to a callable. */
	public function inferredCallable(term:TyInferenceTerm):TyInferenceTerm {
		final resolved = follow(term);
		return resolved.match(Function(_, _, _)) || isInferredCallableResult(term) ? resolved : term;
	}

	function allocate(openMethodParameter:Null<TyOpenMethodParameterId>, kind:TyInferenceVariableKind = Required):TyInferenceTerm {
		requireMutable();
		final identity = new TyInferenceVariable(owner, variables.length, openMethodParameter, kind);
		variables.push(identity);
		solutions.push(null);
		dynamicUses.push(false);
		boundDefaults.push(null);
		fieldRequirements.push([]);
		revision++;
		return Variable(identity);
	}

	/** Preserve structure when an exact expected type contributes a constraint. */
	public static function fromType(type:TyType):TyInferenceTerm {
		if (type.isNullable())
			return Nullable(fromType(type.unwrapNull()));
		if (type.isFunction())
			return Function(type.getFunctionArguments().map(fromType), fromType(type.getFunctionReturn()), type);
		if (type.isAnonymous())
			return Structure(type.getAnonymousFieldTypes().map(fromType), type);
		final identity = type.getNominalIdentity();
		return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(fromType));
	}

	/** Candidate state shares only immutable variable identities and constraint terms. */
	public function fork():TyInferenceSolver {
		requireMutable();
		final candidate = new TyInferenceSolver(owner);
		candidate.followsNull = followsNull;
		candidate.variables = variables.copy();
		candidate.dynamicUses = dynamicUses.copy();
		candidate.boundDefaults = boundDefaults.copy();
		candidate.solutions = [for (solution in solutions) solution == null ? null : copyTerm(solution)];
		candidate.fieldRequirements = [for (fields in fieldRequirements) fields.copy()];
		candidate.parent = this;
		candidate.baseRevision = revision;
		candidate.bindingRevision = bindingRevision;
		return candidate;
	}

	/** Commit only a direct candidate based on the parent's still-current state. */
	public function commit(candidate:TyInferenceSolver):Void {
		validateCandidate(candidate);
		variables = candidate.variables.copy();
		dynamicUses = candidate.dynamicUses.copy();
		boundDefaults = candidate.boundDefaults.copy();
		solutions = [
			for (solution in candidate.solutions)
				solution == null ? null : copyTerm(solution)
		];
		fieldRequirements = [for (fields in candidate.fieldRequirements) fields.copy()];
		bindingRevision = candidate.bindingRevision;
		revision++;
	}

	/** Combined transactions validate every participating owner before publishing any state. */
	@:allow(TyFunctionInference)
	function validateCandidate(candidate:TyInferenceSolver):Void {
		requireMutable();
		if (candidate == null || candidate.parent != this || candidate.baseRevision != revision)
			throw "inference candidate is foreign or stale";
		if (candidate.sealed)
			throw "sealed inference candidate cannot replace mutable state";
	}

	/**
		A field read on an unsolved input adds a requirement to that variable.
		Aliases follow the same variable; forks own independent requirement lists.
		Closed records expose only their existing fields and never grow on reads.
	 */
	public function field(term:TyInferenceTerm, name:String, ?resolveMember:TyInferenceMemberResolver, write:Bool = false):Null<TyInferenceTerm> {
		assertOwned(term);
		return switch follow(term) {
			case Variable(identity):
				final fields = fieldRequirements[identity.ordinal];
				for (i in 0...fields.length) {
					final entry = fields[i];
					if (entry.name != name)
						continue;
					if (write && !entry.writable) {
						requireMutable();
						// Forks share entries, so replace the entry in this branch only.
						fields[i] = {name: name, term: entry.term, writable: true};
						bindingRevision++;
					}
					return entry.term;
				}
				if (sealed)
					throw "field requirement is absent from sealed inference";
				final child = allocate(null, identity.kind);
				fields.push({name: name, term: child, writable: write});
				bindingRevision++;
				child;
			case Structure(fields, signature):
				final ordinal = signature.getAnonymousFieldNames().indexOf(name);
				ordinal < 0 ? null : fields[ordinal];
			case Nullable(inner): field(inner, name, resolveMember, write);
			case Nominal(_, _) | Known(_) if (resolveMember != null):
				final projected = resolveMember(follow(term), name);
				if (projected != null)
					assertOwned(projected);
				projected;
			case Alias(definition, arguments):
				final body = definition.getBody();
				if (body.isAnonymous()) {
					final ordinal = body.getAnonymousFieldNames().indexOf(name);
					ordinal < 0 ? null : substituteAliasTerm(body.getAnonymousFieldTypes()[ordinal], definition.getParameterIds(), arguments);
				} else {
					null;
				}
			case _: null;
		};
	}

	/**
		Array access on an unresolved receiver makes it `Array<element>`, as in Haxe 4.3.7, and
		returns the new element term. Later uses bind the element. A receiver that already has
		field requirements, or any other term, is left alone and gives `null`.
	**/
	public function indexedElement(term:TyInferenceTerm, arrayIdentity:TyNominalTypeId):Null<TyInferenceTerm> {
		assertOwned(term);
		if (sealed)
			return null;
		return switch follow(term) {
			case Variable(identity) if (fieldRequirements[identity.ordinal].length == 0):
				final element = allocate(null, identity.kind);
				constrain(term, Nominal(arrayIdentity, [element])) ? element : null;
			case _: null;
		};
	}

	/**
		Close an omitted input over just the fields its body uses. Keep each
		field's term alive, even when it contains an unsolved closure. The
		signature sorts by name, so its terms must follow the same order.
	**/
	public function projectedInput(input:TyInferenceTerm):Null<TyInferenceTerm> {
		final fields = switch follow(input) {
			case Nullable(inner): return projectedInput(inner);
			case Variable(id) if (id.kind == OmittedInput): fieldRequirements[id.ordinal].copy();
			case _: return null;
		};
		if (fields.length == 0)
			return null;
		fields.sort((a, b) -> a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
		final view = TyType.declaredAnonymous([
			for (field in fields)
				{
					name: field.name,
					type: preview(field.term),
					kind: Variable(false, "default", field.writable ? "default" : "null"),
					isOptional: false,
					visibility: Public,
					metadata: [],
					position: HxPos.unknown()
				}
		]);
		return Structure([for (field in fields) field.term], view);
	}

	/** Failure never retains a binding made while checking an earlier component. */
	public function constrain(left:TyInferenceTerm, right:TyInferenceTerm, ?resolveMember:TyInferenceMemberResolver):Bool {
		requireMutable();
		assertOwned(left);
		assertOwned(right);
		final candidate = fork();
		if (!candidate.unify(copyTerm(left), copyTerm(right), resolveMember))
			return false;
		commit(candidate);
		return true;
	}

	/**
		Infer a member input through a nullable destination without removing that
		destination's wrapper. Exact unification remains unchanged. The selected
		call still has to pass assignment and target-carrier validation.
	 */
	public function constrainNullableInput(expected:TyInferenceTerm, actual:TyInferenceTerm):Bool {
		requireMutable();
		assertOwned(expected);
		assertOwned(actual);
		final candidate = fork();
		function constrainInput(left:TyInferenceTerm, right:TyInferenceTerm):Bool {
			return switch [candidate.follow(left), candidate.follow(right)] {
				case [Variable(_), Known(value)] if (value.isDynamic()):
					candidate.observeDynamicUse(left);
					true;
				case [Nullable(inner), Nullable(value)]: constrainInput(inner, value);
				case [Nullable(inner), value]: constrainInput(inner, value);
				case [Nominal(owner, inputs), Nominal(other, values)] if (owner.equals(other) && inputs.length == values.length):
					var accepted = true;
					for (index in 0...inputs.length)
						if (!constrainInput(inputs[index], values[index])) {
							accepted = false;
							break;
						}
					accepted;
				case _: candidate.unify(left, right);
			};
		}
		if (!constrainInput(expected, actual))
			return false;
		commit(candidate);
		return true;
	}

	/**
		Record explicit Dynamic input or destination evidence without solving shared variables.
		A later typed use can still constrain an alias or report a conflict. Only
		seal applies this fallback to remaining holes owned by this solver.
		A bare destination preserves omitted input annotations; explicit Dynamic
		input evidence can still constrain those variables through other calls.
	 */
	public function observeDynamicUse(term:TyInferenceTerm, preserveOmittedInputs:Bool = false):Void {
		requireMutable();
		assertOwned(term);
		visitDynamicUse(term, false, preserveOmittedInputs);
		revision++;
	}

	/**
		Inspect a candidate after its recorded Dynamic uses, without finalizing this
		owner. Call alignment can check that a deferred fallback satisfies a written
		parameter while later expressions still contribute concrete constraints.
		Only solver-owned variables with actual Dynamic evidence receive defaults;
		immutable Unknown values and unrelated open variables remain unproved.
	 */
	public function previewDynamicUses(term:TyInferenceTerm):TyType {
		assertOwned(term);
		if (sealed)
			return published(term);
		final candidate = fork();
		candidate.applyBoundDefaults();
		candidate.applyDynamicUses();
		candidate.applyRequiredFieldDefaults();
		return candidate.preview(term);
	}

	/** Use the same deferred defaults for speculative observation and final publication. */
	/** Close each constructor argument that no constraint solved to its declared bound. */
	function applyBoundDefaults():Void {
		for (index in 0...boundDefaults.length) {
			final bound = boundDefaults[index];
			if (bound == null)
				continue;
			switch follow(Variable(variables[index])) {
				case Variable(root) if (fieldRequirements[root.ordinal].length == 0):
					solutions[root.ordinal] = Known(bound);
				case _:
			}
		}
	}

	function applyDynamicUses():Void {
		for (index in 0...dynamicUses.length)
			if (dynamicUses[index])
				visitDynamicUse(Variable(variables[index]), true);
	}

	/**
		Seal unconstrained field reads on variables reachable from required concrete slots to
		`Dynamic` (where upstream keeps a monomorph, `haxe_ocaml-0pwiv`), symmetrically across
		unification direction. Omitted method inputs not unified with a required slot keep
		`Unknown` fields, and bare unsolved required variables still fail to seal.
	**/
	function applyRequiredFieldDefaults():Void {
		final visited = new haxe.ds.IntMap<Bool>();
		function visitRequired(term:TyInferenceTerm):Void {
			switch follow(term) {
				case Variable(identity):
					if (visited.exists(identity.ordinal))
						return;
					visited.set(identity.ordinal, true);
					if (fieldRequirements[identity.ordinal].length > 0) {
						for (entry in fieldRequirements[identity.ordinal]) {
							visitRequired(entry.term);
							visitDynamicUse(entry.term, true);
						}
					}
				case Nominal(_, arguments) | Alias(_, arguments):
					for (argument in arguments)
						visitRequired(argument);
				case Nullable(inner):
					visitRequired(inner);
				case Function(arguments, result, _):
					for (argument in arguments)
						visitRequired(argument);
					visitRequired(result);
				case Structure(fields, _):
					for (field in fields)
						visitRequired(field);
				case Known(_):
			}
		}
		for (variable in variables)
			if (!variable.allowsUnknown)
				visitRequired(Variable(variable));
	}

	/** Follow final alias solutions and preserve nominal, callable, and required-field structure. */
	function visitDynamicUse(term:TyInferenceTerm, publish:Bool, preserveOmittedInputs:Bool = false):Void {
		switch follow(term) {
			case Variable(identity):
				if (preserveOmittedInputs && identity.kind == OmittedInput)
					return;
				if (!publish) {
					if (!dynamicUses[identity.ordinal]) {
						dynamicUses[identity.ordinal] = true;
						bindingRevision++;
					}
				} else if (fieldRequirements[identity.ordinal].length > 0) {
					for (field in fieldRequirements[identity.ordinal])
						visitDynamicUse(field.term, true);
				} else {
					solutions[identity.ordinal] = Known(TyType.fromHintText("Dynamic"));
					bindingRevision++;
				}
			case Nominal(_, arguments) | Alias(_, arguments):
				for (argument in arguments)
					visitDynamicUse(argument, publish, preserveOmittedInputs);
			case Nullable(inner):
				visitDynamicUse(inner, publish, preserveOmittedInputs);
			case Function(arguments, result, _):
				for (argument in arguments)
					visitDynamicUse(argument, publish, preserveOmittedInputs);
				visitDynamicUse(result, publish, preserveOmittedInputs);
			case Structure(fields, _):
				for (field in fields)
					visitDynamicUse(field, publish, preserveOmittedInputs);
			case Known(_):
				// Missing concrete type facts are not solver variables and gain no fallback.
		}
	}

	function assertOwned(term:TyInferenceTerm):Void {
		switch term {
			case Variable(identity):
				if (identity.ordinal < 0 || identity.ordinal >= variables.length || variables[identity.ordinal] != identity)
					throw "inference variable belongs to another owner";
			case Nominal(_, arguments):
				for (argument in arguments)
					assertOwned(argument);
			case Alias(definition, arguments):
				if (definition.getParameterIds().length != arguments.length)
					throw "inference alias arguments differ from its definition";
				for (argument in arguments)
					assertOwned(argument);
			case Nullable(inner):
				assertOwned(inner);
			case Function(arguments, result, signature):
				if (!signature.isFunction() || signature.getFunctionArguments().length != arguments.length)
					throw "inference callable arguments differ from their signature";
				for (argument in arguments)
					assertOwned(argument);
				assertOwned(result);
			case Structure(fields, signature):
				if (!signature.isAnonymous() || signature.getAnonymousFieldTypes().length != fields.length)
					throw "inference structural fields differ from their signature";
				for (field in fields)
					assertOwned(field);
			case Known(_):
		}
	}

	static function copyTerm(term:TyInferenceTerm):TyInferenceTerm {
		return switch term {
			case Nominal(identity, arguments): Nominal(identity, arguments.map(copyTerm));
			case Alias(definition, arguments): Alias(definition, arguments.map(copyTerm));
			case Nullable(inner): Nullable(copyTerm(inner));
			case Function(arguments, result, signature): Function(arguments.map(copyTerm), copyTerm(result), signature);
			case Structure(fields, signature): Structure(fields.map(copyTerm), signature);
			case Known(_) | Variable(_): term;
		};
	}

	public function follow(term:TyInferenceTerm):TyInferenceTerm {
		return switch term {
			case Variable(identity) if (solutions[identity.ordinal] != null): follow(solutions[identity.ordinal]);
			case _: term;
		};
	}

	function occurs(identity:TyInferenceVariable, term:TyInferenceTerm):Bool {
		return switch follow(term) {
			case Variable(other): identity == other || fieldRequirements[other.ordinal].filter(entry -> occurs(identity, entry.term)).length > 0;
			case Nominal(_, arguments) | Alias(_, arguments): arguments.filter(argument -> occurs(identity, argument)).length > 0;
			case Nullable(inner): occurs(identity, inner);
			case Function(arguments, result, signature): occurs(identity, result) || arguments.filter(argument -> occurs(identity, argument)).length > 0;
			case Structure(fields, _): fields.filter(field -> occurs(identity, field)).length > 0;
			case Known(_): false;
		};
	}

	function unify(left:TyInferenceTerm, right:TyInferenceTerm, ?resolveMember:TyInferenceMemberResolver):Bool {
		final a = follow(left);
		final b = follow(right);
		return switch [a, b] {
			case [Variable(first), Variable(second)] if (first == second): true;
			case [Variable(first), Variable(second)]:
				if (occurs(first, b) || occurs(second, a)) false; else {
					for (entry in fieldRequirements[first.ordinal]) {
						switch field(b, entry.name, resolveMember, entry.writable) {
							case null: return false;
							case target: if (!unify(entry.term, target, resolveMember)) return false;
						}
					}
					solutions[first.ordinal] = b;
					fieldRequirements[first.ordinal] = [];
					bindingRevision++;
					true;
				}
			case [Variable(identity), value]:
				if (occurs(identity, value)) false; else {
					for (entry in fieldRequirements[identity.ordinal]) {
						final target = field(value, entry.name, resolveMember);
						if (target == null || !unifyFieldRequirement(entry.term, target, resolveMember))
							return false;
					}
					solutions[identity.ordinal] = copyTerm(value);
					bindingRevision++;
					true;
				}
			case [_, Variable(_)]: unify(b, a, resolveMember);
			case [Known(first), Known(second)]: first.getSemanticKey() == second.getSemanticKey();
			case [Nominal(first, firstArguments), Nominal(second, secondArguments)]: first.equals(second) && unifyArguments(firstArguments, secondArguments,
					resolveMember);
			case [Alias(first, firstArguments), Alias(second, secondArguments)]: first == second && unifyArguments(firstArguments, secondArguments,
					resolveMember);
			case [Alias(first, firstArguments), Known(other)]
				if (other.getAliasDefinition() == first
					&& firstArguments.length == other.getTypeArguments()
						.length): unifyArguments(firstArguments, other.getTypeArguments().map(fromType), resolveMember);
			case [Known(other), Alias(second, secondArguments)]
				if (other.getAliasDefinition() == second
					&& secondArguments.length == other.getTypeArguments()
						.length): unifyArguments(other.getTypeArguments().map(fromType), secondArguments, resolveMember);
			case [Nullable(first), Nullable(second)]: unify(first, second, resolveMember);
			// `typeEqual` only: `Null<T>` and a concrete `T` are equal (see `followsNull`).
			case [Nullable(first), _] if (followsNull): unify(first, b, resolveMember);
			case [_, Nullable(second)] if (followsNull): unify(a, second, resolveMember);
			case [
				Function(firstArguments, firstResult, firstSignature),
				Function(secondArguments, secondResult, secondSignature)
			]: matchingCallableRules(firstSignature,
				secondSignature) && unifyArguments(firstArguments, secondArguments, resolveMember) && unify(firstResult, secondResult, resolveMember);
			case [Structure(first, firstSignature), Structure(second, secondSignature)]: matchingStructuralRules(firstSignature, secondSignature,
					followsNull) && unifyArguments(first, second, resolveMember);
			case _: false;
		};
	}

	/**
		Discharge one required field against a concrete member type, allowing non-null-safe
		`Null<T>` <-> `T` return/value unification (e.g. `Array<String>.shift():Null<String>`
		discharging a field call requirement `shift():String`).
	**/
	function unifyFieldRequirement(required:TyInferenceTerm, supplied:TyInferenceTerm, ?resolveMember:TyInferenceMemberResolver):Bool {
		if (unify(required, supplied, resolveMember))
			return true;
		final a = follow(required);
		final b = follow(supplied);
		return switch [a, b] {
			case [Function(rArgs, rRet, rSig), Function(sArgs, sRet, sSig)]
				if (matchingCallableRules(rSig, sSig) && unifyArguments(rArgs, sArgs, resolveMember)):
				switch [follow(rRet), follow(sRet)] {
					case [rInner, Nullable(sInner)]: unify(rInner, sInner, resolveMember);
					case [Nullable(rInner), sInner]: unify(rInner, sInner, resolveMember);
					case _: false;
				};
			case [rInner, Nullable(sInner)]: unify(rInner, sInner, resolveMember);
			case [Nullable(rInner), sInner]: unify(rInner, sInner, resolveMember);
			case _: false;
		};
	}

	/** Exact unification preserves calling rules; assignment variance belongs to call compatibility. */
	static function matchingCallableRules(left:TyType, right:TyType):Bool {
		final first = left.getFunctionParameters();
		final second = right.getFunctionParameters();
		if (first.length != second.length)
			return false;
		for (index in 0...first.length)
			if (first[index].isOptional != second[index].isOptional || first[index].isRest != second[index].isRest)
				return false;
		return true;
	}

	/** Compare field contracts independently of the child types being solved. Assignment remains a separate relation. */
	static function matchingStructuralRules(left:TyType, right:TyType, ignoreOptional:Bool):Bool {
		final first = left.getAnonymousFields();
		final second = right.getAnonymousFields();
		if (first.length != second.length)
			return false;
		for (index in 0...first.length)
			if (structuralRuleKey(first[index], ignoreOptional) != structuralRuleKey(second[index], ignoreOptional))
				return false;
		return true;
	}

	/**
		A field's name, access, visibility and (unless `ignoreOptional`) optionality, without its type.
		Exact unification keeps the optional flag; `typeEqual` drops it, as Haxe 4.3.7 `type_eq` does
		(`?tag:Int` and `tag:Null<Int>` are equal fields there).
	 */
	static function structuralRuleKey(field:TyAnonymousField, ignoreOptional:Bool):String {
		final erased = TyAnonymousField.withType(field, TyType.unknown());
		return TyAnonymousField.semanticKey({
			name: erased.name,
			type: erased.type,
			kind: erased.kind,
			isOptional: ignoreOptional ? false : erased.isOptional,
			visibility: erased.visibility,
			metadata: erased.metadata,
			position: erased.position
		});
	}

	function unifyArguments(left:Array<TyInferenceTerm>, right:Array<TyInferenceTerm>, ?resolveMember:TyInferenceMemberResolver):Bool {
		if (left.length != right.length)
			return false;
		for (index in 0...left.length)
			if (!unify(left[index], right[index], resolveMember))
				return false;
		return true;
	}

	/** Return a fresh immutable type graph; an unresolved variable is never Dynamic. */
	public function requireSolved(term:TyInferenceTerm):TyType {
		assertOwned(term);
		return materialize(term, true);
	}

	/** Unknown components are temporary candidate evidence, never publication authority. */
	public function preview(term:TyInferenceTerm):TyType {
		assertOwned(term);
		return materialize(term, false);
	}

	/** Sealed omitted inputs retain explicit Unknown leaves; ordinary required variables still need complete evidence. */
	public function published(term:TyInferenceTerm):TyType {
		if (!sealed)
			throw "inference publication requires a sealed owner";
		assertOwned(term);
		return materialize(term, true, true);
	}

	/**
		Materialize a sealed term for executable backend projection, replacing only proven ununified
		`OpenFunctionResult` monomorphs (`()->?`) with their runtime erased `Dynamic` representation.
		Every other unsolved variable keeps `Unknown` so backends continue to fail closed on missing facts.
	**/
	public function publishedForBackend(term:TyInferenceTerm):TyType {
		if (!sealed)
			throw "inference publication requires a sealed owner";
		assertOwned(term);
		return materialize(term, true, true, true);
	}

	function materialize(term:TyInferenceTerm, complete:Bool, permitOmitted:Bool = false, eraseOpenFunctionResult:Bool = false):TyType {
		return switch follow(term) {
			case Variable(identity):
				final fields = fieldRequirements[identity.ordinal];
				if (fields.length > 0)
					return TyType.anonymous(fields.map(entry -> entry.name),
						fields.map(entry -> materialize(entry.term, complete, permitOmitted, eraseOpenFunctionResult)));
				if (eraseOpenFunctionResult && identity.kind == OpenFunctionResult)
					return TyType.fromHintText("Dynamic");
				if (complete && !(permitOmitted && identity.allowsUnknown))
					throw "inference variable remains unsolved: " + identity.owner + "#" + identity.ordinal;
				TyType.unknown();
			case Known(type):
				if (complete && !isComplete(type))
					throw "inference cannot publish an incomplete concrete type in " + owner + ": " + type.getSemanticKey();
				type;
			case Nominal(identity,
				arguments): TyType.nominal(identity, arguments.map(argument -> materialize(argument, complete, permitOmitted, eraseOpenFunctionResult)));
			case Alias(definition,
				arguments): TyType.aliasApplication(definition,
					arguments.map(argument -> materialize(argument, complete, permitOmitted, eraseOpenFunctionResult)));
			case Nullable(inner): TyType.nullable(materialize(inner, complete, permitOmitted, eraseOpenFunctionResult));
			case Function(arguments, result,
				signature): signature.withFunctionTypes(arguments.map(argument -> materialize(argument, complete, permitOmitted, eraseOpenFunctionResult)),
					materialize(result, complete, permitOmitted, eraseOpenFunctionResult));
			case Structure(fields,
				signature): signature.withAnonymousTypes(fields.map(field -> materialize(field, complete, permitOmitted, eraseOpenFunctionResult)));
		};
	}

	/** An unresolved field nested inside a known structural type is still incomplete. */
	static function isComplete(type:TyType):Bool {
		if (type == null || type.isUnknown() || type.isUnresolved())
			return false;
		if (type.isNullable() && !isComplete(type.unwrapNull()))
			return false;
		if (type.isFunction() && !isComplete(type.getFunctionReturn()))
			return false;
		for (child in type.getTypeArguments().concat(type.getFunctionArguments()).concat(type.getAnonymousFieldTypes()))
			if (!isComplete(child))
				return false;
		return true;
	}

	/** Publish permitted open method variables only after protecting every required-concrete dependency. */
	function publishOpenMethods():Void {
		final required = new haxe.ds.IntMap<Bool>();
		function requireConcrete(term:TyInferenceTerm):Void {
			switch follow(term) {
				case Variable(identity):
					required.set(identity.ordinal, true);
					for (entry in fieldRequirements[identity.ordinal])
						requireConcrete(entry.term);
				case Nominal(_, arguments) | Alias(_, arguments):
					for (argument in arguments)
						requireConcrete(argument);
				case Nullable(inner):
					requireConcrete(inner);
				case Function(arguments, result, signature):
					for (argument in arguments)
						requireConcrete(argument);
					requireConcrete(result);
				case Structure(fields, _):
					for (field in fields)
						requireConcrete(field);
				case Known(type):
					if (type.hasOpenMethodParameter())
						throw "required inference cannot publish an open method parameter";
			}
		}
		for (variable in variables)
			if (variable.openMethodParameter == null && !variable.allowsUnknown)
				requireConcrete(Variable(variable));
		// Choose the earliest admitted identity in an alias group independently
		// of which direction unification used to link the variables.
		final identities = new haxe.ds.IntMap<TyOpenMethodParameterId>();
		for (variable in variables)
			if (variable.openMethodParameter != null)
				switch follow(Variable(variable)) {
					case Variable(root) if (!required.exists(root.ordinal) && !identities.exists(root.ordinal)):
						identities.set(root.ordinal, variable.openMethodParameter);
					case _:
				}
		for (ordinal => identity in identities)
			solutions[ordinal] = Known(TyType.openMethodParameter(identity));
	}

	/** Apply Dynamic-use and empty-array defaults after constraints, then publish open methods and admitted unknown inputs. */
	public function seal():Void {
		requireMutable();
		final candidate = fork();
		candidate.applyBoundDefaults();
		candidate.applyDynamicUses();
		candidate.applyRequiredFieldDefaults();
		candidate.publishOpenMethods();
		for (variable in candidate.variables)
			try {
				candidate.materialize(Variable(variable), true, variable.allowsUnknown);
			} catch (message:String) {
				throw message + " while sealing " + variable.owner + "#" + variable.ordinal;
			}
		commit(candidate);
		sealed = true;
		bindingRevision++;
		revision++;
	}

	static function substituteAliasTerm(type:TyType, parameters:Array<TyTypeParameterId>, arguments:Array<TyInferenceTerm>):TyInferenceTerm {
		final parameter = type.getTypeParameterIdentity();
		if (parameter != null)
			for (i in 0...parameters.length)
				if (i < arguments.length && parameters[i].equals(parameter))
					return arguments[i];
		final alias = type.getAliasDefinition();
		if (alias != null && type.getTypeArguments().length > 0)
			return Alias(alias, type.getTypeArguments().map(arg -> substituteAliasTerm(arg, parameters, arguments)));
		if (type.isNullable())
			return Nullable(substituteAliasTerm(type.unwrapNull(), parameters, arguments));
		if (type.isFunction())
			return Function(type.getFunctionArguments().map(arg -> substituteAliasTerm(arg, parameters, arguments)),
				substituteAliasTerm(type.getFunctionReturn(), parameters, arguments), type);
		if (type.isAnonymous())
			return Structure(type.getAnonymousFieldTypes().map(field -> substituteAliasTerm(field, parameters, arguments)), type);
		final identity = type.getNominalIdentity();
		return identity == null ? Known(type) : Nominal(identity, type.getTypeArguments().map(arg -> substituteAliasTerm(arg, parameters, arguments)));
	}
}
