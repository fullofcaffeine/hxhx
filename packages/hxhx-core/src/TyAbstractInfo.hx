/**
	Semantic surface for a Haxe abstract declaration.

	An abstract remains its own Haxe type even when the generated program stores
	its values as a simpler type such as `Int`. This record keeps that distinction,
	plus the conversions declared in headers such as `from Int to Float`, so the
	shared typer can decide which operations are legal before a backend chooses a
	target-language representation. Operator declarations are cataloged by source
	token without assigning mutation or writeback rules.
**/
class TyAbstractInfo extends TyNominalInfo {
	final underlyingType:TyType;
	final typeParameters:Array<TyTypeParameterId>;
	final implicitFromTypes:Array<TyType>;
	final implicitToTypes:Array<TyType>;
	final unaryOperators:haxe.ds.StringMap<Array<TyAbstractOperatorInfo>>;
	final binaryOperators:haxe.ds.StringMap<Array<TyAbstractBinaryOperatorInfo>>;
	final indexedDeclarations:Array<TyDeclarationInfo>;
	final enumDomain:Null<TyEnumAbstractDomain>;
	final multiTypePolicy:Null<TyMultiTypePolicy>;
	final coreType:Bool;
	final transitive:Bool;
	final callable:Bool;
	final arrayAccessForwarded:Bool;
	final forwarding:Bool;
	final forwardedFields:Null<Array<String>>;
	final forwardingStatics:Bool;
	final forwardedStaticFields:Null<Array<String>>;
	var fieldReader:Null<TyDeclarationInfo>;
	final callOperators:Array<TyDeclarationInfo> = [];

	public function new(identity:TyNominalTypeId, shortName:String, modulePath:String, fields:haxe.ds.StringMap<TyFieldInfo>,
			properties:haxe.ds.StringMap<TyPropertyInfo>, staticMethods:haxe.ds.StringMap<TyFunSig>, instanceMethods:haxe.ds.StringMap<TyFunSig>,
			staticMethodLists:haxe.ds.StringMap<Array<TyFunSig>>, instanceMethodLists:haxe.ds.StringMap<Array<TyFunSig>>,
			declarations:Array<TyDeclarationInfo>, underlyingType:TyType, typeParameters:Array<TyTypeParameterId>, implicitFromTypes:Array<TyType>,
			implicitToTypes:Array<TyType>, visibility:HxVisibility, policies:{
			enumDomain:Null<TyEnumAbstractDomain>,
			multiType:Null<TyMultiTypePolicy>,
			?coreType:Bool,
			?transitive:Bool,
			?callable:Bool,
			?arrayAccessForwarded:Bool,
			?forwarding:Bool,
			?forwardedFields:Null<Array<String>>,
			?forwardingStatics:Bool,
			?forwardedStaticFields:Null<Array<String>>,
			?allowTargets:Array<String>
		}) {
		super(identity, shortName, modulePath, fields, properties, staticMethods, instanceMethods, staticMethodLists, instanceMethodLists, declarations,
			visibility, false, null, policies.allowTargets);
		this.underlyingType = underlyingType;
		this.typeParameters = typeParameters == null ? [] : typeParameters.copy();
		this.implicitFromTypes = implicitFromTypes == null ? [] : implicitFromTypes.copy();
		this.implicitToTypes = implicitToTypes == null ? [] : implicitToTypes.copy();
		this.unaryOperators = new haxe.ds.StringMap();
		this.binaryOperators = new haxe.ds.StringMap();
		this.indexedDeclarations = [];
		this.enumDomain = policies.enumDomain;
		this.multiTypePolicy = policies.multiType;
		this.coreType = policies.coreType == true;
		this.transitive = policies.transitive == true;
		this.callable = policies.callable == true;
		this.arrayAccessForwarded = policies.arrayAccessForwarded == true;
		this.forwarding = policies.forwarding == true;
		this.forwardedFields = policies.forwardedFields == null ? null : policies.forwardedFields.copy();
		this.forwardingStatics = policies.forwardingStatics == true;
		this.forwardedStaticFields = policies.forwardedStaticFields == null ? null : policies.forwardedStaticFields.copy();
		}

	/** Null for ordinary abstracts; otherwise retain the exact declaration-bound specialization policy. */
	public function getMultiTypePolicy():Null<TyMultiTypePolicy>
		return multiTypePolicy;

	/**
		Whether the abstract is a `@:coreType`: it has no backing type, and its target defines
		its representation (eval's `eval.luv.Async`, `Int` in the standard library).
	**/
	public function isCoreType():Bool
		return coreType;

	/** An adjacent abstract header may participate in the same implicit conversion. */
	public function isTransitive():Bool
		return transitive;

	/** Whether the abstract is declared `@:callable` so values may be invoked as their underlying callable type. */
	public function isCallable():Bool
		return callable;

	/** Whether the abstract declaration carries type-level `@:arrayAccess` forwarding to its underlying type. */
	public function isArrayAccessForwarded():Bool
		return arrayAccessForwarded;

	/** Whether the abstract is declared `@:forward` (with or without a field list). */
	public function isForwarding():Bool
		return forwarding;

	/**
		Whether the abstract forwards the instance field `name` to its underlying type.
		Returns `false` without `@:forward`, `true` for bare `@:forward` / `@:forward()`, and
		otherwise checks the union of identifiers listed in `@:forward(...)` metadata entries.
	**/
	public function forwardsField(name:String):Bool {
		if (!forwarding || name == null || name.length == 0)
			return false;
		if (forwardedFields == null)
			return true;
		return forwardedFields.indexOf(name) >= 0;
	}

	/** Whether the abstract is declared `@:forwardStatics` (with or without a field list). */
	public function isForwardingStatics():Bool
		return forwardingStatics;

	/**
		Whether the abstract forwards the static field `name` to its underlying type.
		Returns `false` without `@:forwardStatics`, `true` for bare `@:forwardStatics` /
		`@:forwardStatics()`, and otherwise checks the listed identifiers.
	**/
	public function forwardsStaticField(name:String):Bool {
		if (!forwardingStatics || name == null || name.length == 0)
			return false;
		if (forwardedStaticFields == null)
			return true;
		return forwardedStaticFields.indexOf(name) >= 0;
	}

	/**
		Whether this abstract explicitly declares an instance field, instance property, or instance
		method named `name`. Static members do not shadow forwarded underlying instance members.
	**/
	public function hasDeclaredInstanceMember(name:String):Bool {
		final field = fieldInfo(name);
		if (field != null && !field.getIsStatic())
			return true;
		final prop = propertyInfo(name);
		if (prop != null && !prop.getIsStatic())
			return true;
		return instanceMethodCandidates(name).length > 0;
	}

	/** Whether this abstract explicitly declares a static field, static property, or static method named `name`. **/
	public function hasDeclaredStaticMember(name:String):Bool {
		final field = fieldInfo(name);
		if (field != null && field.getIsStatic())
			return true;
		final prop = propertyInfo(name);
		if (prop != null && prop.getIsStatic())
			return true;
		return staticMethodCandidates(name).length > 0;
	}

	/**
		The `@:op(a.b)` method that reads an unknown field by name (`resolve(name:String):T`), or
		null. Haxe 4.3.7 turns `value.width` into `value.resolve("width")` when `width` is no member.
	**/
	public function getFieldReader():Null<TyDeclarationInfo>
		return fieldReader;

	public function setFieldReader(declaration:TyDeclarationInfo):Void
		fieldReader = declaration;

	public function addCallOperator(declaration:TyDeclarationInfo):Void
		callOperators.push(declaration);

	/** A single instance call operator can use ordinary method selection. Static
		operators and competing declarations need their own receiver and overload rules. */
	public function instanceCallOperator():Null<TyDeclarationInfo> {
		if (callOperators.length != 1)
			return null;
		final declaration = callOperators[0];
		return declaration.getIsStatic()
			|| declaration.getMetadata().indexOf("macro") >= 0
			|| instanceMethodCandidates(declaration.getSignature().getName()).length != 1 ? null : declaration;
	}

	/** Ordered enum members before backing-value erasure; null for ordinary abstracts. */
	public function getEnumDomain():Null<TyEnumAbstractDomain>
		return enumDomain;

	static function unaryKey(op:HxUnaryOperator, fixity:HxUnaryFixity):String {
		return HxUnaryOperatorTools.sourceToken(op) + "|" + (fixity == HxUnaryFixity.Prefix ? "prefix" : "postfix");
	}

	public function getUnderlyingType():TyType
		return underlyingType;

	public function getTypeParameters():Array<String>
		return [for (parameter in typeParameters) parameter.getName()];

	/** Exact abstract-level generic binder identities in declared order. **/
	public function getTypeParameterIds():Array<TyTypeParameterId>
		return typeParameters.copy();

	/** Types that Haxe may convert into this abstract through its header `from` declarations. **/
	public function getImplicitFromTypes():Array<TyType>
		return implicitFromTypes.copy();

	/** Types that Haxe may obtain from this abstract through its header `to` declarations. **/
	public function getImplicitToTypes():Array<TyType>
		return implicitToTypes.copy();

	public function addUnaryOperator(info:TyAbstractOperatorInfo):Void {
		final key = unaryKey(info.getOperator(), info.getFixity());
		final candidates = unaryOperators.exists(key) ? unaryOperators.get(key) : [];
		candidates.push(info);
		unaryOperators.set(key, candidates);
	}

	public function getUnaryOperators(op:HxUnaryOperator, fixity:HxUnaryFixity):Array<TyAbstractOperatorInfo> {
		final key = unaryKey(op, fixity);
		return unaryOperators.exists(key) ? unaryOperators.get(key) : [];
	}

	public function getAllUnaryOperators():Array<TyAbstractOperatorInfo> {
		final out = new Array<TyAbstractOperatorInfo>();
		for (candidates in unaryOperators)
			for (candidate in candidates)
				out.push(candidate);
		return out;
	}

	public function addBinaryOperator(info:TyAbstractBinaryOperatorInfo):Void {
		final key = info.getOperator();
		final candidates = binaryOperators.exists(key) ? binaryOperators.get(key) : [];
		candidates.push(info);
		binaryOperators.set(key, candidates);
	}

	public function getBinaryOperators(op:String):Array<TyAbstractBinaryOperatorInfo>
		return binaryOperators.exists(op) ? binaryOperators.get(op) : [];

	public function getAllBinaryOperators():Array<TyAbstractBinaryOperatorInfo> {
		final out = new Array<TyAbstractBinaryOperatorInfo>();
		for (candidates in binaryOperators)
			for (candidate in candidates)
				out.push(candidate);
		return out;
	}

	/** Indexed helpers retain source order: the first applicable declaration wins, including mixed static/instance forms. */
	public function addIndexedDeclaration(declaration:TyDeclarationInfo):Void {
		if (indexedDeclarations.indexOf(declaration) < 0)
			indexedDeclarations.push(declaration);
	}

	public function getIndexedDeclarations():Array<TyDeclarationInfo>
		return indexedDeclarations.copy();
}
