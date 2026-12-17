import haxe.ds.StringMap;

/**
	Polymorphic scheme for one statement-level named generic local function.

	Why
	- In Haxe, a local declaration such as `function identity<T>(value:T):T return value;`
	  can be called multiple times with different types (`identity(3)` and `identity("ok")`),
	  so each direct call must instantiate fresh type arguments for `T` independently.
	- Assigning or passing the function as a value (`var alias = identity;`) instead fixes
	  one fresh monomorphic instantiation for that alias, so `alias(3); alias("ok");` is a
	  compile error (`String should be Int`).

	What
	- Owns the local function's lexical symbol identity, its nested-function `TyTypeParameterId`
	  binders, its resolved constraint bounds, and its generic callable type (`(value:T) -> T`).
	- `withCallableType` produces an updated scheme once typing the function's body settles an
	  omitted return type (for example `function make<T>(o:A<T>) return o;` settling to
	  `(o:A<T>) -> A<T>`).
	- `instantiateCall` delegates argument unification, abstract cast conversions (`from T`),
	  and constraint validation to `TyMethodGenericBinding.bindLocalGenericCall`.
**/
class TyLocalGenericScheme {
	final symbolKey:String;
	final name:String;
	final typeParameters:Array<TyTypeParameterId>;
	final constraints:StringMap<Array<TyType>>;
	final callableType:TyType;
	final signature:TyFunSig;
	final pos:HxPos;

	public function new(symbolKey:String, name:String, typeParameters:Array<TyTypeParameterId>, constraints:StringMap<Array<TyType>>, callableType:TyType,
			pos:HxPos) {
		if (symbolKey == null || symbolKey.length == 0)
			throw "local generic scheme requires a lexical symbol identity";
		if (callableType == null || !callableType.isFunction())
			throw "local generic scheme requires a function type";
		this.symbolKey = symbolKey;
		this.name = name == null ? "" : name;
		this.typeParameters = typeParameters == null ? [] : typeParameters.copy();
		this.constraints = copyConstraints(constraints);
		this.callableType = callableType;
		this.pos = pos == null ? HxPos.unknown() : pos;
		this.signature = buildSignature(this.name, callableType, this.pos);
	}

	public function getSymbolKey():String
		return symbolKey;

	public function getName():String
		return name;

	public function getTypeParameters():Array<TyTypeParameterId>
		return typeParameters.copy();

	public function getConstraints():StringMap<Array<TyType>>
		return copyConstraints(constraints);

	public function getCallableType():TyType
		return callableType;

	public function getSignature():TyFunSig
		return signature;

	public function getPos():HxPos
		return pos;

	/** Return a copy of this scheme with its settled generic callable type after body inference. */
	public function withCallableType(updated:TyType):TyLocalGenericScheme
		return new TyLocalGenericScheme(symbolKey, name, typeParameters, constraints, updated, pos);

	/**
		Instantiate this local generic function independently for one direct call site.

		Checks arity first, then delegates generic binding, abstract conversions, and
		constraint proofs to `TyMethodGenericBinding.bindLocalGenericCall`.
	**/
	public function instantiateCall(actual:Array<TyType>, index:TyperIndex, acceptsConstraint:(TyType, TyType) -> Bool,
			acceptsArgument:(TyType, TyType) -> Bool):{
		final instantiatedCallable:Null<TyType>;
		final expectedArguments:Array<TyType>;
		final error:Null<String>;
	} {
		if (!signature.acceptsArity(actual.length)) {
			final expected = signature.getArgs().length;
			final message = actual.length < expected ? "Not enough arguments" : "Too many arguments";
			return {instantiatedCallable: null, expectedArguments: [], error: message};
		}
		return TyMethodGenericBinding.bindLocalGenericCall({
			parameters: typeParameters,
			constraints: constraints,
			signature: signature,
			callableType: callableType,
			actual: actual,
			index: index,
			acceptsConstraint: acceptsConstraint,
			acceptsArgument: acceptsArgument
		});
	}

	static function copyConstraints(source:Null<StringMap<Array<TyType>>>):StringMap<Array<TyType>> {
		final out = new StringMap<Array<TyType>>();
		if (source != null)
			for (key => bounds in source)
				out.set(key, bounds == null ? [] : bounds.copy());
		return out;
	}

	static function buildSignature(name:String, callable:TyType, pos:HxPos):TyFunSig {
		final params = callable.getFunctionParameters();
		final argNames = [for (param in params) param.name == null ? "" : param.name];
		final argTypes = [
			for (param in params)
				param.isRest ? TyType.unresolved("haxe.Rest", [param.type]) : param.type
		];
		final argOptional = [for (param in params) param.isOptional];
		final argRest = [for (param in params) param.isRest];
		return new TyFunSig(name, false, argNames, argTypes, argOptional, argRest, callable.getFunctionReturn(), pos);
	}
}
