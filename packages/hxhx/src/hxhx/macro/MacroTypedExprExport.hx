package hxhx.macro;

import TyAnonymousField.TyAnonymousFieldKind;
import haxe.macro.Expr;
import hxhx.macro.MacroBuildFieldsExport.MacroContextExportError;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;

/**
	Encode a compiler `TypedExpr` tree onto `MacroSyntaxWireWriter` as a public
	`haxe.macro.Type.TypedExpr` payload for `Context.typeExpr` (`context.typeExpr`).

	Why this is a dedicated module
	- `MacroTypeServices` already owns type-handle serialization, metadata overlays, and
	  `Context.resolveType`/`getType`/`follow`/`unify`. Keeping `TypedExpr` AST export here avoids
	  mega-file gravity while reusing `MacroTypeServices`'s `MacroTypeHandles`, `writeType`,
	  `writeVariableField`, `writeMethodField`, `anonymousField`, and `writeSingleEnumField`.
	- On the plugin side, `hxhxmacrohost.MacroTypeWire.readTypedExpr` decodes the exact same wire
	  layout into real `haxe.macro.Type.TypedExpr` records with canonical `TVar` identity and
	  compiler-backed `Ref<ClassType>` / `Ref<EnumType>` / `Ref<DefType>` / `Ref<AbstractType>`.

	Key Haxe 4.3.7 parity invariants
	- Instance method reads on classes (`a.f`, `"foo".charAt`) encode `FClosure({c, params}, cf)`.
	- Instance method reads on anonymous structures or typedefs to anonymous structures (`t.f`)
	  encode `FClosure(null, cf)`.
	- Instance data fields on classes (`a.v`, `"foo".length`) encode `FInstance(c, params, cf)`.
	- Static fields and static methods encode `FStatic(c, cf)`; enum constructors encode
	  `FEnum(e, ef)`.
	- Anonymous structure data fields encode `FAnon(cf)`.
	- `@:forward` abstract receivers (`@:forward abstract TestAb(TestTd)`) unwrap into an unsafe
	  `TCast(receiver, null)` whose type preserves the declared underlying `TType(TestTd, [])`
	  without following typedefs away.
	- Local variables backed by the same `TyLocalBinding` share one stable integer `TVar.id` across
	  declarations (`TVar`, `TFunction`, `TFor`, `TTry`) and reads (`TLocal`).
**/
/**
	Acyclic callback surface provided by `MacroTypeServices` so `MacroTypedExprExport` stays
	strictly leaf-ward and introduces no OCaml `module rec` cycle.
**/
typedef MacroTypedExprExportHost = {
	final index:TyperIndex;
	final activeContext:TyperContext;
	final callFile:String;
	final resolveNominalInfo:(String) -> Null<TyNominalInfo>;
	final writeType:(MacroSyntaxWireWriter, TyType) -> Void;
	final writeTypes:(MacroSyntaxWireWriter, Array<TyType>) -> Void;
	final writeVariableField:(MacroSyntaxWireWriter, TyFieldInfo, Position) -> Void;
	final writeMethodField:(MacroSyntaxWireWriter, TyNominalInfo, TyDeclarationInfo, Array<TyDeclarationInfo>, Position) -> Void;
	final anonymousField:(MacroSyntaxWireWriter, TyAnonymousField) -> Void;
	final writeEnumConstructorField:(MacroSyntaxWireWriter, TyNominalInfo, Int) -> Void;
	final declarationPosition:(TyNominalInfo) -> Position;
	final nominalTypeOf:(TyNominalInfo) -> TyType;
	final nominalLabel:(TyNominalInfo) -> String;
	final aliasLabel:(TyAliasDefinition) -> String;
	final positionOf:(String, HxPos) -> Position;
	final writeRef:(MacroSyntaxWireWriter, Int, String) -> Void;
}

class MacroTypedExprExport {
	final host:MacroTypedExprExportHost;
	final writer:MacroSyntaxWireWriter;
	final varIdsByKey:haxe.ds.StringMap<Int>;
	final generationPhase:Bool;
	final crossGeneration:Bool;
	final preserveRawSwitch:Bool;
	final scopeKey:Null<String>;
	// Only the root method owns this metadata. Nested functions have their own arguments.
	var methodParameters:Null<Array<Metadata>>;
	final captured = new haxe.ds.StringMap<Bool>();
	final declarationCopies = new haxe.ds.StringMap<Int>();
	final enumSwitch = new MacroEnumSwitch();
	var maps:Null<TypedMapProviderLowering>;
	var untypedDepth:Int = 0;
	var nextCompId:Int = 0;
	var sourceFile:String;
	var nearest:Null<HxPos>;
	var caller:Null<TyDeclarationInfo>;
	var returnType:Null<TyType>;

	function new(host:MacroTypedExprExportHost, writer:MacroSyntaxWireWriter, generationPhase:Bool, scopeKey:Null<String>, preserveRawSwitch:Bool = false) {
		this.host = host;
		this.writer = writer;
		this.varIdsByKey = new haxe.ds.StringMap<Int>();
		this.generationPhase = generationPhase;
		// Haxe 4.3.7 keeps a returned switch as a value on the cross target.
		crossGeneration = generationPhase && MacroState.contextDefinedValue("target.name") == "cross";
		this.preserveRawSwitch = preserveRawSwitch;
		this.scopeKey = scopeKey;
	}

	/** Serialize `root` onto `writer`, using `rootPos` and `rootType` as authoritative root facts. */
	public static function write(host:MacroTypedExprExportHost, writer:MacroSyntaxWireWriter, root:TypedExpr, rootType:TyType, rootPos:Position,
			?parameters:Array<Metadata>, generationPhase:Bool = false, ?scopeKey:String, preserveRawSwitch:Bool = false, ?caller:TyDeclarationInfo,
			?sourceFile:String):Void {
		final exporter = new MacroTypedExprExport(host, writer, generationPhase, scopeKey, preserveRawSwitch);
		exporter.methodParameters = parameters;
		exporter.caller = caller;
		exporter.sourceFile = sourceFile ?? host.callFile;
		if (generationPhase)
			exporter.collectCaptures(root, 0, new haxe.ds.StringMap<Int>());
		final effectiveRootType = rootType != null && !rootType.isUnknown() ? rootType : root.getType();
		exporter.writeNode(root, rootPos, true, effectiveRootType);
	}

	/**
		The reader interns the first TVar it receives, before seeing a nested closure.
		Collect outer reads first using the typer's identities, so shadowing is harmless.
		A named local function belongs to the surrounding scope, its arguments to the inner one.
	**/
	function collectCaptures(node:TypedExpr, depth:Int, owners:haxe.ds.StringMap<Int>):Void {
		final tag = node.getTag();
		final inner = tag == SourceFunction || tag == Lambda ? depth + 1 : depth;
		for (binding in node.getLocalBindings()) {
			final key = binding.getIdentity().getCanonicalKey();
			if (tag == LocalRead) {
				final owner = owners.get(key);
				if (owner != null && owner < depth)
					captured.set(key, true);
			} else {
				owners.set(key, binding.getKind() == NamedFunction ? depth : inner);
			}
		}
		for (child in node.getExpressions())
			collectCaptures(child, inner, owners);
	}

	function writeNode(node:TypedExpr, fallbackPos:Position, isRoot:Bool, ?overrideType:TyType):Void {
		final previousPosition = nearest;
		nearest = node.getPosition() ?? nearest;
		writePositioned(node, fallbackPos, isRoot, overrideType);
		nearest = previousPosition;
	}

	function writePositioned(node:TypedExpr, fallbackPos:Position, isRoot:Bool, overrideType:Null<TyType>):Void {
		final pos = isRoot ? fallbackPos : nodePosition(node, fallbackPos);
		if (crossGeneration && node.getTag() == Binary && node.getTexts()[0] == "<<") {
			final operands = node.getExpressions();
			if (operands[0].getTag() == IntValue && operands[1].getTag() == IntValue) {
				writeNode(TypedExpr.intLiteral(operands[0].getIntValue() << operands[1].getIntValue(), node.getType(), node.getPosition()), pos, true);
				return;
			}
		}
		final nodeType = overrideType != null ? overrideType : node.getType();
		final exprs = node.getExpressions();
		final texts = node.getTexts();
		if (generationPhase && node.getTag().match(NameRead | FieldRead)) {
			final literal = MacroGenerationValues.inlineConstant(node);
			if (literal != null) {
				writeNode(literal, pos, true, nodeType);
				return;
			}
		}
		switch node.getTag() {
			case NullValue:
				writer.string("TConst");
				writer.string("TNull");
				writeTrailer(pos, nodeType);
			case BoolValue:
				writer.string("TConst");
				writer.string("TBool");
				writer.bool(node.getBoolValue());
				writeTrailer(pos, nodeType);
			case IntValue:
				writer.string("TConst");
				writer.string("TInt");
				writer.int(node.getIntValue());
				writeTrailer(pos, nodeType);
			case FloatValue:
				writer.string("TConst");
				writer.string("TFloat");
				writer.string(formatFloat(node.getFloatValue()));
				writeTrailer(pos, nodeType);
			case StringValue:
				writer.string("TConst");
				writer.string("TString");
				writer.string(texts.length > 0 ? texts[0] : "");
				writeTrailer(pos, nodeType);
			case ThisValue:
				writer.string("TConst");
				writer.string("TThis");
				writeTrailer(pos, nodeType);
			case SuperValue:
				writer.string("TConst");
				writer.string("TSuper");
				writeTrailer(pos, nodeType);
			case LocalRead:
				final name = texts.length > 0 ? texts[0] : "";
				final bindings = node.getLocalBindings();
				final binding = bindings.length > 0 ? bindings[0] : null;
				final varType = binding != null ? binding.getType() : nodeType;
				writer.string("TLocal");
				writeTVar(name, varType, binding, false, null, true);
				writeTrailer(pos, nodeType);
			case NameRead:
				writeNameRead(node, pos, nodeType);
			case EnumValue:
				writeEnumValue(node, pos, nodeType);
			case RuntimeTypeValue:
				writeRuntimeTypeValue(node, pos, nodeType);
			case RuntimeTypeTest:
				writeRuntimeTypeTest(node, pos, nodeType);
			case FieldRead | NullSafeFieldRead:
				writeFieldRead(node, pos, nodeType);
			case Call:
				final converted = generationPhase ? MacroGenerationValues.stringConversion(host.index, node) : null;
				if (converted != null)
					writeNode(converted, pos, true, nodeType);
				else
					writeCall(node, pos, nodeType);
			case TraceCall:
				writer.string("TCall");
				writeSyntheticIdent("trace", TyType.unknown(), pos);
				writeNodeList(exprs, pos);
				writeTrailer(pos, nodeType);
			case NewValue:
				writeNewValue(node, pos, nodeType);
			case Binary:
				final op = parseBinop(texts.length > 0 ? texts[0] : "");
				writer.string("TBinop");
				writer.binop(op);
				if (crossGeneration && op == OpAdd && nodeType.getDisplay() == "String")
					for (i in 0...exprs.length)
						exprs[i] = MacroGenerationValues.stringOperand(host.index, exprs[i], enumSwitch);
				final compare = crossGeneration && (op == OpEq || op == OpNotEq);
				writeNode(exprs[0], pos, false, compare && exprs[0].getTag() == NullValue ? exprs[1].getType() : null);
				writeNode(exprs[1], pos, false, compare && exprs[1].getTag() == NullValue ? exprs[0].getType() : null);
				writeTrailer(pos, nodeType);
			case Assign:
				writer.string("TBinop");
				writer.binop(OpAssign);
				writeNode(exprs[0], pos, false);
				// A contextual literal keeps the structure's optional fields in its type, without creating absent values.
				final target = generationPhase
					&& exprs[1].getTag() == Anonymous ? TyAliasExpansion.revealNonNullable(exprs[0].getType()) : null;
				writeNode(exprs[1], pos, false, target != null && target.isAnonymous() ? target : null);
				writeTrailer(pos, nodeType);
			case CompoundAssign:
				final op = parseCompoundBinop(texts.length > 0 ? texts[0] : "");
				writer.string("TBinop");
				writer.binop(op);
				writeNode(exprs[0], pos, false);
				writeNode(exprs[1], pos, false);
				writeTrailer(pos, nodeType);
			case Range | FixedRange:
				writer.string("TBinop");
				writer.binop(OpInterval);
				writeNode(exprs[0], pos, false);
				writeNode(exprs[1], pos, false);
				writeTrailer(pos, nodeType);
			case Unary:
				var operand = exprs[0];
				final negate = node.getUnaryOperator() == Negate && node.getUnaryFixity() == Prefix;
				while (generationPhase && negate && operand.getTag() == Parenthesized)
					operand = operand.getExpressions()[0];
				if (negate && operand.getTag() == IntValue) {
					writer.string("TConst");
					writer.string("TInt");
					// A host with wider integers must still wrap the minimum Haxe Int.
					final v = operand.getIntValue();
					writer.int(v == -2147483647 - 1 ? v : -v);
				} else if (negate && operand.getTag() == FloatValue) {
					writer.string("TConst");
					writer.string("TFloat");
					// Add the sign to the spelling so host numeric formatting cannot discard negative zero.
					final literal = formatFloat(operand.getFloatValue());
					writer.string(StringTools.startsWith(literal, "-") ? literal.substr(1) : "-" + literal);
				} else {
					writer.string("TUnop");
					writer.unop(convertUnop(node.getUnaryOperator()));
					writer.bool(node.getUnaryFixity() == HxUnaryFixity.Postfix);
					writeNode(exprs[0], pos, false);
				}
				writeTrailer(pos, nodeType);
			case ArrayAccess:
				writer.string("TArray");
				writeNode(exprs[0], pos, false);
				writeNode(exprs[1], pos, false);
				writeTrailer(pos, nodeType);
			case ArrayDecl:
				if (crossGeneration && TypedMapProviderLowering.isMap(nodeType)) {
					// Direct generation hooks can receive source trees before the standalone provider pass.
					if (maps == null)
						maps = new TypedMapProviderLowering(host.index, scopeKey ?? "macro");
					writeNode(maps.lower(node.withType(nodeType)), pos, true, nodeType);
				} else if (crossGeneration && exprs.length == 1 && exprs[0].getTag() == SourceFor) {
					writeBlock(MacroGenerationLoop.comprehension(exprs[0], nodeType, enumSwitch), pos, nodeType);
				} else if (exprs.length == 1 && (exprs[0].getTag() == SourceFor || exprs[0].getTag() == ControlFor)) {
					writeSourceForComprehension(exprs[0], pos, nodeType);
				} else {
					writer.string("TArrayDecl");
					writeNodeList(exprs, pos);
					writeTrailer(pos, nodeType);
				}
			case Anonymous:
				writer.string("TObjectDecl");
				if (texts.length != exprs.length)
					throw new MacroTypeUnsupported("inconsistent object fields and values in typed expression");
				writer.count(texts.length);
				for (slot in 0...texts.length) {
					writer.string(texts[slot]);
					writeNode(exprs[slot], pos, false);
				}
				writeTrailer(pos, nodeType);
			case Parenthesized | CheckType:
				writer.string("TParenthesis");
				writeNode(exprs[0], pos, false, crossGeneration && exprs[0].getType().isUnknown() ? nodeType : null);
				writeTrailer(pos, nodeType);
			case PrivateAccess:
				writer.string("TMeta");
				writer.metadataEntry({name: ":privateAccess", params: [], pos: pos});
				writeNode(exprs[0], pos, false);
				writeTrailer(pos, nodeType);
			case Untyped:
				if (exprs.length != 1)
					throw new MacroTypeUnsupported("expected a single operand for Untyped");
				untypedDepth++;
				try {
					writeNode(exprs[0], pos, isRoot, nodeType);
				} catch (error:MacroTypeUnsupported) {
					untypedDepth--;
					throw error;
				}
				untypedDepth--;
			case TargetScope | FeatureDefinition:
				if (exprs.length != 1)
					throw new MacroTypeUnsupported("expected a single operand for " + Std.string(node.getTag()));
				writeNode(exprs[0], pos, isRoot, nodeType);
			case Block | SourceGroup | ControlRegion:
				final promoted = crossGeneration ? MacroGenerationValues.promotedLocal(host.index, node) : null;
				if (promoted != null) {
					if (nodeType.isDynamic())
						writeNode(promoted, pos, true);
					else {
						final raw = TypedExpr.castValue(promoted, "", exprs[1].getExpressions()[0].getType(), node.getPosition(), true);
						final converted = TypedExpr.castValue(raw, "", nodeType, node.getPosition(), true);
						writeNode(TypedExpr.metadata(":implicitCast", "", converted, node.getPosition()), pos, true);
					}
					return;
				}
				final call = generationPhase && node.getTag() == Block ? MacroGenerationExpressions.forwardedCall(node) : null;
				if (call == null)
					writeBlock(exprs, pos, nodeType);
				else
					writeCall(call, pos, nodeType);
			case VariableDeclaration | Temporary:
				writeVariableDeclaration(node, pos, nodeType);
			case VariableDeclarations:
				if (exprs.length == 1) {
					writeNode(exprs[0], pos, isRoot, nodeType);
				} else {
					writeBlock(exprs, pos, nodeType);
				}
			case SourceFunction:
				final previous = returnType;
				returnType = nodeType.getFunctionReturn();
				writeSourceFunction(node, pos, nodeType, isRoot);
				returnType = previous;
			case Lambda:
				writeLambda(node, pos, nodeType);
			case SourceFor | ControlFor:
				final loop = crossGeneration ? MacroGenerationLoop.lower(node, enumSwitch) : null;
				if (loop != null)
					writeBlock(loop, pos, TyType.fromHintText("Void"));
				else
					writeForLoop(node, pos, nodeType);
			case SourceIf | Ternary | ControlBranch:
				writer.string("TIf");
				writeNode(exprs[0], pos, false);
				final contextual = crossGeneration && node.getTag() == Ternary;
				writeNode(exprs[1], pos, false, contextual && exprs[1].getType().isUnknown() ? nodeType : null);
				if (exprs.length >= 3)
					writeNode(exprs[2], pos, false, contextual && exprs[2].getType().isUnknown() ? nodeType : null);
				else
					writer.absent();
				writeTrailer(pos, nodeType);
			case WhileExpr | ControlWhile:
				writer.string("TWhile");
				writeNode(exprs[0], pos, false);
				if (exprs.length == 2) {
					writeNode(exprs[1], pos, false);
				} else {
					writeBlock(exprs.slice(1), pos, TyType.fromHintText("Void"));
				}
				writer.bool(node.getWhileKind() == HxWhileKind.Normal);
				writeTrailer(pos, nodeType);
			case SwitchExpr | ControlSwitch:
				final lowered = crossGeneration ? MacroGenerationSwitch.lower(node, enumSwitch, enumOwner(node) != null) : null;
				if (lowered == null)
					writeSwitch(node, pos, nodeType);
				else
					writeNode(lowered, pos, true, nodeType);
			case SourceTry | ControlTry:
				writeTry(node, pos, nodeType);
			case ReturnExpr:
				if (returnedEnumSwitch(node) != null) {
					writeBlock([node], pos, nodeType);
					return;
				}
				writer.string("TReturn");
				if (exprs.length > 0) {
					final value = exprs[0];
					final contextual = crossGeneration && value.getTag().match(NullValue | ThrowExpr | Ternary | SwitchExpr);
					writeNode(value, pos, false, contextual ? returnType : null);
				} else
					writer.absent();
				writeTrailer(pos, nodeType);
			case BreakExpr:
				writer.string("TBreak");
				writeTrailer(pos, nodeType);
			case ContinueExpr:
				writer.string("TContinue");
				writeTrailer(pos, nodeType);
			case ThrowExpr:
				writer.string("TThrow");
				writeNode(exprs[0], pos, false);
				writeTrailer(pos, nodeType);
			case Cast:
				if (crossGeneration && node.isRepresentationPreservingCast() && exprs[0].getTag() == Ternary)
					writeNode(exprs[0], pos, true, nodeType);
				else
					writeCast(node, pos, nodeType);
			case Metadata:
				writeMetadata(node, pos, nodeType);
			case ArrayComprehension:
				writeArrayComprehension(node, pos, nodeType);
			case ArrayAppend:
				final intType = TyType.fromHintText("Int");
				final pushType = TyType.functionType([exprs[1].getType()], intType);
				final push = TypedExpr.fieldRead(exprs[0], "push", pushType, node.getPosition());
				writer.string("TCall");
				writeFieldRead(push, pos, pushType, true);
				writeNodeList([exprs[1]], pos);
				writeTrailer(pos, intType);
			case MapInsert:
				writer.string("TCall");
				writer.string("TField");
				writeNode(exprs[0], pos, false);
				writer.string("FDynamic");
				writer.string("set");
				writeTrailer(pos, TyType.unknown());
				writeNodeList([exprs[1], exprs[2]], pos);
				writeTrailer(pos, nodeType);
			case MacroExpr | MacroType | Opaque | IteratorProtocol | ControlPatternAttempts | FeatureSelection:
				throw new MacroTypeUnsupported("TypedExpr node `" + Std.string(node.getTag()) + "` cannot be exported to a macro yet");
		}
	}

	function normalizeBlockChildren(children:Array<TypedExpr>):Array<TypedExpr> {
		final flattened = new Array<TypedExpr>();
		for (child in children) {
			if (child.getTag() == VariableDeclarations) {
				for (decl in child.getExpressions())
					flattened.push(decl);
			} else {
				final result = returnedEnumSwitch(child);
				final item = result == null ? child : MacroEnumSwitch.returning(result);
				if (result != null || enumOwner(item) != null) {
					// A generated statement switch is Void when every arm exits or when it has an empty default branch.
					final voidSwitch = generationPhase && (item.getType().isNoNormalCompletion() || hasEmptySwitchDefault(item));
					enumSwitch.append(voidSwitch ? item.withType(TyType.fromHintText("Void")) : item, flattened);
				} else {
					flattened.push(item);
				}
			}
		}
		return flattened;
	}

	function writeBlock(children:Array<TypedExpr>, pos:Position, nodeType:TyType):Void {
		final flattened = normalizeBlockChildren(children);
		// Only a block's last expression can supply a value. In statement position
		// an assignment in one arm must not require a value from the other arm.
		if (crossGeneration)
			for (i in 0...flattened.length) {
				final item = flattened[i];
				if ((i + 1 < flattened.length || nodeType.isVoid()) && item.getTag().match(SourceIf | ControlBranch | Ternary))
					flattened[i] = item.withType(TyType.fromHintText("Void"));
			}
		if (generationPhase && flattened.length == 1) {
			final singleOwner = enumOwner(flattened[0]);
			if (singleOwner != null
				&& MacroEnumSwitch.subject(flattened[0]).getTag() == LocalRead
				&& (!crossGeneration
					|| (!enumSwitch.needsNullTest(flattened[0]) && !MacroGenerationPatterns.needsPlan(flattened[0].getPatterns())))
				&& isSingleConstructorEnum(singleOwner)) {
				writeEnumSwitch(flattened[0], singleOwner, pos, nodeType, true);
				return;
			}
		}
		writer.string("TBlock");
		writeNodeList(flattened, pos);
		writeTrailer(pos, flattened.length == 1 && enumOwner(flattened[0]) != null ? flattened[0].getType() : nodeType);
	}

	function writeNodeList(items:Array<TypedExpr>, pos:Position):Void {
		writer.count(items.length);
		for (item in items)
			writeNode(item, pos, false);
	}

	function writeNameRead(node:TypedExpr, pos:Position, nodeType:TyType, ?callDecl:TyDeclarationInfo):Void {
		final texts = node.getTexts();
		final name = texts.length > 0 ? texts[0] : "";
		final decl = callDecl ?? node.getDeclaration();
		if (decl != null && (decl.getIsStatic() || callDecl != null)) {
			final owner = host.resolveNominalInfo(decl.getOwner().getCanonicalName());
			if (owner != null) {
				if (owner.getIsEnum() || decl.getIsEnumConstructor()) {
					final ctorIndex = findEnumConstructorIndex(owner, decl.getSignature().getName());
					if (ctorIndex >= 0) {
						writer.string("TField");
						writeNominalTypeExpr(owner, pos);
						writeEnumFieldAccess(owner, ctorIndex);
						writeTrailer(pos, nodeType);
						return;
					}
				}
				writer.string("TField");
				if (decl.getIsStatic()) {
					writeNominalTypeExpr(owner, pos);
					writer.string("FStatic");
					writeClassRef(owner);
				} else {
					final current = host.nominalTypeOf(owner);
					writer.string("TConst");
					writer.string("TThis");
					writeTrailer(pos, current);
					writer.string("FInstance");
					writeClassRef(owner);
					host.writeTypes(writer, current.getTypeArguments());
				}
				host.writeMethodField(writer, owner, decl, [], host.declarationPosition(owner));
				writeTrailer(pos, nodeType);
				return;
			}
		}
		final field = node.getFieldInfo();
		if (field != null) {
			final owner = host.resolveNominalInfo(field.getOwner().getCanonicalName());
			if (owner != null) {
				if (field.getIsStatic()) {
					if (owner.getIsEnum()) {
						final ctorIndex = findEnumConstructorIndex(owner, field.getName());
						if (ctorIndex >= 0) {
							writer.string("TField");
							writeNominalTypeExpr(owner, pos);
							writeEnumFieldAccess(owner, ctorIndex);
							writeTrailer(pos, nodeType);
							return;
						}
					}
					writer.string("TField");
					writeNominalTypeExpr(owner, pos);
					writer.string("FStatic");
					writeClassRef(owner);
					host.writeVariableField(writer, field, host.declarationPosition(owner));
					writeTrailer(pos, nodeType);
					return;
				}
				if (!Std.isOfType(owner, TyAbstractInfo) && !owner.getIsEnum()) {
					final currentType = host.nominalTypeOf(owner);
					writer.string("TField");
					writer.string("TConst");
					writer.string("TThis");
					writeTrailer(pos, currentType);
					writer.string("FInstance");
					writeClassRef(owner);
					host.writeTypes(writer, currentType.getTypeArguments());
					host.writeVariableField(writer, field, host.declarationPosition(owner));
					writeTrailer(pos, nodeType);
					return;
				}
			}
		}
		if (untypedDepth > 0) {
			writeSyntheticIdent(name, nodeType, pos);
			return;
		}
		throw new MacroTypeUnsupported("unresolved name `" + name + "` in typed expression");
	}

	function writeEnumValue(node:TypedExpr, pos:Position, nodeType:TyType, ?constructor:TyDeclarationInfo):Void {
		final texts = node.getTexts();
		final name = constructor == null ? texts[0] : constructor.getSignature().getName();
		// A bare constructor callee has a function type. Its declaration owns the enum.
		final identity = constructor == null ? TyAliasExpansion.revealNonNullable(nodeType).getNominalIdentity() : constructor.getOwner();
		final owner = identity == null ? null : host.resolveNominalInfo(identity.getCanonicalName());
		if (owner != null && owner.getIsEnum()) {
			final ctorIndex = findEnumConstructorIndex(owner, name);
			if (ctorIndex >= 0) {
				writer.string("TField");
				writeNominalTypeExpr(owner, pos);
				writeEnumFieldAccess(owner, ctorIndex);
				writeTrailer(pos, nodeType);
				return;
			}
		}
		if (untypedDepth > 0 && constructor == null) {
			writeSyntheticIdent(name, nodeType, pos);
			return;
		}
		throw new MacroTypeUnsupported("unresolved enum constructor `" + name + "` in typed expression");
	}

	function writeRuntimeTypeValue(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final target = node.getRuntimeTypeTarget();
		if (target == null)
			throw new MacroTypeUnsupported("missing runtime type target in typed expression");
		writer.string("TTypeExpr");
		writeRuntimeTargetModuleType(target);
		writeTrailer(pos, nodeType);
	}

	function writeRuntimeTypeTest(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final exprs = node.getExpressions();
		final target = node.getRuntimeTypeTarget();
		writer.string("TCall");
		final stdInfo = host.resolveNominalInfo("Std");
		if (stdInfo != null) {
			final isOfTypeDecl = stdInfo.declarationForSignature(stdInfo.staticMethod("isOfType"));
			if (isOfTypeDecl != null) {
				writer.string("TField");
				writeNominalTypeExpr(stdInfo, pos);
				writer.string("FStatic");
				writeClassRef(stdInfo);
				host.writeMethodField(writer, stdInfo, isOfTypeDecl, [], host.declarationPosition(stdInfo));
				writeTrailer(pos, TyType.unknown());
			} else {
				writeSyntheticIdent("Std.isOfType", TyType.unknown(), pos);
			}
		} else {
			writeSyntheticIdent("Std.isOfType", TyType.unknown(), pos);
		}
		writer.count(2);
		writeNode(exprs[0], pos, false);
		if (target != null) {
			writer.string("TTypeExpr");
			writeRuntimeTargetModuleType(target);
			writeTrailer(pos, target.getValueType());
		} else {
			writeSyntheticIdent("Dynamic", TyType.unknown(), pos);
		}
		writeTrailer(pos, nodeType);
	}

	function writeFieldRead(node:TypedExpr, pos:Position, nodeType:TyType, isCallTarget:Bool = false, ?callDecl:TyDeclarationInfo):Void {
		final exprs = node.getExpressions();
		final texts = node.getTexts();
		final receiver = exprs[0];
		final fieldName = texts.length > 0 ? texts[0] : "";

		// Static method or enum constructor access (e.g. `Math.max`, `Main.scale`, `Mode.Slow(10)`).
		final decl = callDecl ?? node.getDeclaration();
		if (decl != null && decl.getIsStatic()) {
			final owner = host.resolveNominalInfo(decl.getOwner().getCanonicalName());
			if (owner != null) {
				if (owner.getIsEnum() || decl.getIsEnumConstructor()) {
					final ctorIndex = findEnumConstructorIndex(owner, decl.getSignature().getName());
					if (ctorIndex >= 0) {
						writer.string("TField");
						if (receiver.getTag() == RuntimeTypeValue)
							writeNode(receiver, pos, false);
						else
							writeNominalTypeExpr(owner, pos);
						writeEnumFieldAccess(owner, ctorIndex);
						writeTrailer(pos, nodeType);
						return;
					}
				}
				writer.string("TField");
				if (receiver.getTag() == RuntimeTypeValue)
					writeNode(receiver, pos, false);
				else
					writeNominalTypeExpr(owner, pos);
				writer.string("FStatic");
				writeClassRef(owner);
				host.writeMethodField(writer, owner, decl, [], host.declarationPosition(owner));
				writeTrailer(pos, nodeType);
				return;
			}
		}

		// Static field or enum constructor access (e.g. `Color.Red`, `Foo.BAR`).
		final field = node.getFieldInfo();
		if (field != null && field.getIsStatic()) {
			final owner = host.resolveNominalInfo(field.getOwner().getCanonicalName());
			if (owner != null) {
				if (owner.getIsEnum()) {
					final ctorIndex = findEnumConstructorIndex(owner, field.getName());
					if (ctorIndex >= 0) {
						writer.string("TField");
						if (receiver.getTag() == RuntimeTypeValue)
							writeNode(receiver, pos, false);
						else
							writeNominalTypeExpr(owner, pos);
						writeEnumFieldAccess(owner, ctorIndex);
						writeTrailer(pos, nodeType);
						return;
					}
				}
				writer.string("TField");
				if (receiver.getTag() == RuntimeTypeValue)
					writeNode(receiver, pos, false);
				else
					writeNominalTypeExpr(owner, pos);
				writer.string("FStatic");
				writeClassRef(owner);
				host.writeVariableField(writer, field, host.declarationPosition(owner));
				writeTrailer(pos, nodeType);
				return;
			}
		}

		// Enum constructor value read (`Mode.Slow` not called directly): `memberResolver` omits
		// parameterized enum constructors from `decl`/`field`, leaving `RuntimeTypeValue` on receiver.
		if (receiver.getTag() == RuntimeTypeValue) {
			final target = receiver.getRuntimeTypeTarget();
			final declId = target == null ? null : target.getDeclarationIdentity();
			final owner = declId == null ? null : host.resolveNominalInfo(declId.getCanonicalName());
			if (owner != null && owner.getIsEnum()) {
				final ctorIndex = findEnumConstructorIndex(owner, fieldName);
				if (ctorIndex >= 0) {
					writer.string("TField");
					writeNode(receiver, pos, false);
					writeEnumFieldAccess(owner, ctorIndex);
					writeTrailer(pos, nodeType);
					return;
				}
			}
		}

		// Instance access: unwrap any `@:forward` abstract layers while preserving the underlying
		// `TType(...)` alias on the cast receiver (`Issue8919`: `@:forward abstract TestAb(TestTd)`).
		final unwrapped = unwrapForwardingAbstracts(receiver.getType(), fieldName, decl != null || field != null);
		final effectiveReceiverType = unwrapped.effectiveType;
		final revealed = TyAliasExpansion.revealNonNullable(effectiveReceiverType);

		// 1. Instance method access (`a.f` -> `FClosure`, `a.f(x)` -> `FInstance`).
		if (decl != null && !decl.getIsStatic()) {
			final declOwner = host.resolveNominalInfo(decl.getOwner().getCanonicalName());
			final receiverClass = resolveClassForInstanceReceiver(revealed, declOwner);
			writer.string("TField");
			writeReceiverWithForwardCasts(receiver, unwrapped.castTypes, pos);
			final abstractOwner = Std.downcast(declOwner, TyAbstractInfo);
			if (isCallTarget && abstractOwner != null && abstractOwner.getIndexedDeclarations().contains(decl)) {
				writer.string("FInstance");
				writeClassRef(declOwner);
				host.writeTypes(writer, revealed.getTypeArguments());
			} else if (isCallTarget && receiverClass != null) {
				writer.string("FInstance");
				writeClassRefOrPrimitive(receiverClass.info, receiverClass.primitiveName);
				host.writeTypes(writer, receiverClass.params);
			} else {
				writer.string("FClosure");
				if (receiverClass != null) {
					writeClassRefOrPrimitive(receiverClass.info, receiverClass.primitiveName);
					host.writeTypes(writer, receiverClass.params);
				} else {
					writer.absent();
				}
			}
			if (declOwner != null)
				host.writeMethodField(writer, declOwner, decl, [], host.declarationPosition(declOwner));
			else
				writeSyntheticClassField(fieldName, nodeType, true, pos);
			writeTrailer(pos, nodeType);
			return;
		}

		// 2. Instance variable/property read (`a.v`, `"foo".length`).
		if (field != null && !field.getIsStatic()) {
			final fieldOwner = host.resolveNominalInfo(field.getOwner().getCanonicalName());
			final receiverClass = resolveClassForInstanceReceiver(revealed, fieldOwner);
			if (receiverClass != null) {
				writer.string("TField");
				writeReceiverWithForwardCasts(receiver, unwrapped.castTypes, pos);
				writer.string("FInstance");
				writeClassRefOrPrimitive(receiverClass.info, receiverClass.primitiveName);
				host.writeTypes(writer, receiverClass.params);
				if (fieldOwner != null)
					host.writeVariableField(writer, field, host.declarationPosition(fieldOwner));
				else
					writeSyntheticClassField(fieldName, nodeType, false, pos);
				writeTrailer(pos, nodeType);
				return;
			}
		}

		// 3. Anonymous structure or typedef-to-anon receiver (`t.f` -> `FClosure(null, cf)`, `t.f()` / `a.s` -> `FAnon(cf)`).
		if (revealed.isAnonymous()) {
			final anonField = findAnonymousField(revealed, fieldName);
			writer.string("TField");
			writeReceiverWithForwardCasts(receiver, unwrapped.castTypes, pos);
			if (anonField != null) {
				switch anonField.kind {
					case Method(_) if (!isCallTarget):
						writer.string("FClosure");
						writer.absent();
						host.anonymousField(writer, anonField);
					case Method(_) | Variable(_, _, _):
						writer.string("FAnon");
						host.anonymousField(writer, anonField);
				}
			} else {
				writer.string("FDynamic");
				writer.string(fieldName);
			}
			writeTrailer(pos, nodeType);
			return;
		}

		// 4. Fallback lookup on nominal/primitive class receiver (e.g. forwarded field on a class).
		final receiverClass = resolveClassForInstanceReceiver(revealed, null);
		if (receiverClass != null && receiverClass.info != null) {
			final resolvedField = host.activeContext.instanceField(fieldName, receiverClass.info);
			if (resolvedField != null) {
				writer.string("TField");
				writeReceiverWithForwardCasts(receiver, unwrapped.castTypes, pos);
				writer.string("FInstance");
				writeClassRefOrPrimitive(receiverClass.info, receiverClass.primitiveName);
				host.writeTypes(writer, receiverClass.params);
				host.writeVariableField(writer, resolvedField, host.declarationPosition(receiverClass.info));
				writeTrailer(pos, nodeType);
				return;
			}
			final methodOwner = host.activeContext.instanceMethodOwner(fieldName, receiverClass.info);
			if (methodOwner != null) {
				final candidates = methodOwner.instanceMethodCandidates(fieldName);
				if (candidates.length > 0) {
					final resolvedMethod = methodOwner.declarationForSignature(candidates[0]);
					if (resolvedMethod != null) {
						writer.string("TField");
						writeReceiverWithForwardCasts(receiver, unwrapped.castTypes, pos);
						if (isCallTarget) {
							writer.string("FInstance");
						} else {
							writer.string("FClosure");
						}
						writeClassRefOrPrimitive(receiverClass.info, receiverClass.primitiveName);
						host.writeTypes(writer, receiverClass.params);
						host.writeMethodField(writer, methodOwner, resolvedMethod, [], host.declarationPosition(methodOwner));
						writeTrailer(pos, nodeType);
						return;
					}
				}
			}
		}

		// 5. Dynamic / unresolved field access.
		writer.string("TField");
		writeReceiverWithForwardCasts(receiver, unwrapped.castTypes, pos);
		writer.string("FDynamic");
		writer.string(fieldName);
		writeTrailer(pos, nodeType);
	}

	/**
		Unwrap `@:forward` abstract layers when `fieldName` is forwarded rather than declared
		directly on the abstract.

		Crucially preserves typedef applications (`TType(TestTd, [])`) on the unwrapped receiver
		type instead of calling `TyAliasExpansion.reveal` (`Issue8919`).
	**/
	function unwrapForwardingAbstracts(receiverType:TyType, fieldName:String, hasDirectMember:Bool):{castTypes:Array<TyType>, effectiveType:TyType} {
		final castTypes = new Array<TyType>();
		var current = receiverType;
		final visited = new Array<String>();
		while (current != null && !hasDirectMember) {
			final nonNull = current.isNullable() ? current.unwrapNull() : current;
			final identity = nonNull.getNominalIdentity();
			if (identity == null)
				break;
			final canonical = identity.getCanonicalName();
			if (visited.indexOf(canonical) >= 0)
				break;
			final nominal = host.resolveNominalInfo(canonical);
			final info:Null<TyAbstractInfo> = nominal != null && Std.isOfType(nominal, TyAbstractInfo) ? cast nominal : null;
			if (info == null || !info.forwardsField(fieldName) || info.isCoreType())
				break;
			if (info.hasDeclaredInstanceMember(fieldName))
				break;
			visited.push(canonical);
			final underlying = resolveDeclaredAbstractUnderlying(info, nonNull);
			castTypes.push(underlying);
			current = underlying;
			// Stop if the underlying type is a typedef alias so we preserve `TType(...)`.
			if (underlying.getAliasDefinition() != null)
				break;
		}
		return {castTypes: castTypes, effectiveType: current};
	}

	/**
		Resolve `info`'s declared underlying type while keeping typedef applications (`TType`)
		unexpanded (`Issue8919`: `@:forward abstract TestAb(TestTd)` preserves `TType(TestTd, [])`
		on the unwrapped cast receiver). Falls back to `info.getUnderlyingType()` when source
		metadata is unavailable.
	**/
	function resolveDeclaredAbstractUnderlying(info:TyAbstractInfo, receiverType:TyType):TyType {
		final module = host.index.getRegisteredModule(info.getModulePath());
		if (module != null) {
			final parsed = ResolvedModule.getParsed(module);
			final decl = parsed.getDecl();
			final packagePath = HxModuleDecl.getPackagePath(decl);
			final directives = HxModuleDecl.getDirectives(decl);
			for (cls in HxModuleDecl.getClasses(decl)) {
				if (HxClassDecl.getName(cls) != info.getShortName())
					continue;
				final underlyingHint = abstractUnderlyingHint(HxClassDecl.getMetadata(cls));
				if (underlyingHint != null && StringTools.trim(underlyingHint).length > 0) {
					try {
						final syntax = HxTypedefParser.parseTypeHint(underlyingHint);
						final resolutionContext:TyTypeDeclaration.TyTypeResolutionContext = {
							packagePath: packagePath,
							modulePath: info.getModulePath(),
							directives: directives,
							filePath: parsed.getFilePath(),
							position: HxPos.unknown(),
							parameters: info.getTypeParameterIds()
						};
						final resolved = host.index.resolveParsedMacroType(syntax, resolutionContext, "macro-forward:" + info.getFullName()).getType();
						return TyNominalApplication.applyType(host.index, info, receiverType, resolved);
					} catch (_:HxParseError) {} catch (_:TyperError) {} catch (_:String) {}
				}
				break;
			}
		}
		return TyNominalApplication.applyType(host.index, info, receiverType, info.getUnderlyingType());
	}

	static function abstractUnderlyingHint(metadata:Array<String>):Null<String> {
		if (metadata == null)
			return null;
		final prefix = "__hxhx_abstract_underlying=";
		for (entry in metadata)
			if (entry != null && StringTools.startsWith(entry, prefix))
				return entry.substr(prefix.length);
		return null;
	}

	function writeReceiverWithForwardCasts(receiver:TypedExpr, castTypes:Array<TyType>, pos:Position):Void {
		if (castTypes.length == 0) {
			writeNode(receiver, pos, false);
			return;
		}
		writeForwardCastLayer(receiver, castTypes, castTypes.length - 1, pos);
	}

	function writeForwardCastLayer(receiver:TypedExpr, castTypes:Array<TyType>, index:Int, pos:Position):Void {
		writer.string("TCast");
		if (index == 0)
			writeNode(receiver, pos, false);
		else
			writeForwardCastLayer(receiver, castTypes, index - 1, pos);
		writer.absent();
		writeTrailer(pos, castTypes[index]);
	}

	function resolveClassForInstanceReceiver(revealed:TyType, fallbackOwner:Null<TyNominalInfo>):Null<{
		info:Null<TyNominalInfo>,
		primitiveName:Null<String>,
		params:Array<TyType>
	}> {
		if (revealed.isPrimitive() && revealed.getDisplay() == "String")
			return {info: host.resolveNominalInfo("String"), primitiveName: "String", params: []};
		final identity = revealed.getNominalIdentity();
		if (identity != null) {
			// FInstance and FClosure name the declaring class, with its applied ancestor arguments.
			if (fallbackOwner != null && !identity.equals(fallbackOwner.getIdentity())) {
				final ancestor = TyNominalAncestor.view(host.index, revealed, fallbackOwner.getIdentity());
				if (ancestor != null)
					return {info: fallbackOwner, primitiveName: null, params: ancestor.getTypeArguments()};
			}
			final info = host.resolveNominalInfo(identity.getCanonicalName());
			if (info != null && !Std.isOfType(info, TyAbstractInfo) && !info.getIsEnum())
				return {info: info, primitiveName: null, params: revealed.getTypeArguments()};
		}
		if (fallbackOwner != null && !Std.isOfType(fallbackOwner, TyAbstractInfo) && !fallbackOwner.getIsEnum())
			return {info: fallbackOwner, primitiveName: null, params: revealed.getTypeArguments()};
		return null;
	}

	/** Project interior omissions from the typer's checked slots. A spread
		keeps its operand until the evaluator reaches that argument. */
	function writeArguments(node:TypedExpr, args:Array<TypedExpr>, pos:Position, ?receiver:TypedExpr):Void {
		var binding = node.getNamedArguments()?.getArguments() ?? node.getArgumentBinding();
		final ctor = node.getConstructorApplication();
		if (ctor != null) {
			final kinds = @:privateAccess TypedExpr.operandKinds(args);
			binding = ctor.requireArgumentBinding(@:privateAccess TypedExpr.operandTypes(args, kinds), kinds);
		}
		if (binding != null)
			args = TyCallArgumentProjection.project(binding.getSlots(), args, TypedExpr.nullValue(TyType.unknown(), node.getPosition()),
				binding.getOperandTypes().length);
		// PosInfos is supplied by generation, after validating and aligning the authored operands.
		if (ctor != null && crossGeneration && caller != null)
			args = MacroGenerationArguments.constructor(node, args, caller, sourceFile, nearest);
		writer.count(args.length + (receiver == null ? 0 : 1));
		if (receiver != null)
			writeNode(receiver, pos, false);
		final kinds = @:privateAccess TypedExpr.operandKinds(args);
		for (i => arg in args)
			switch kinds[i] {
				case Value:
					writeNode(arg, pos, false);
				case Spread:
					final at = nodePosition(arg, pos);
					writer.string("TUnop");
					writer.unop(OpSpread);
					writer.bool(false);
					writeNode(arg.getExpressions()[1], at, false);
					writeTrailer(at, arg.getType());
			}
	}

	/** Structural iterator results retain the declared typedef and its applied receiver parameters on the wire. */
	function declaredResult(decl:TyDeclarationInfo, receiver:TyType, result:TyType):TyType {
		final owner = host.index.getByFullName(decl.getOwner().getCanonicalName());
		final header = host.index.getTypeDeclaration(decl.getOwner().getCanonicalName());
		final hint = HxFunctionDecl.getReturnTypeHint(decl.getSourceDeclaration());
		if (header == null || owner == null || hint == null || hint == "" || decl.getTypeParameterIds().length > 0)
			return result;
		final ctx = header.getContext();
		final declared = try host.index.resolveParsedMacroType(HxTypedefParser.parseTypeHint(hint), {
			modulePath: ctx.modulePath,
			packagePath: ctx.packagePath,
			directives: ctx.directives,
			filePath: ctx.filePath,
			position: decl.getPosition(),
			parameters: TyNominalApplication.parameterIds(owner)
		}, decl.getIdentity().getCanonicalKey()).getType() catch (_:HxParseError) {
			return result;
		} catch (_:TyperError) {
			return result;
		}
		final applied = TyNominalApplication.applyType(host.index, owner, receiver, declared);
		return applied.getAliasDefinition() != null
			&& TyAliasExpansion.reveal(applied).getSemanticKey() == result.getSemanticKey() ? applied : result;
	}

	function writeCall(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final exprs = node.getExpressions();
		final callee = exprs[0];
		final args = exprs.slice(1);
		final decl = node.getDeclaration();
		// The standard Any promotion is an unchecked cast. Its payload (including null)
		// has no abstract method to dispatch, and the receiver must run exactly once.
		if (decl != null
			&& decl.getOwner().getCanonicalName() == "Any"
			&& decl.getSignature().getName() == "__promote"
			&& !decl.getIsStatic()
			&& callee.getTag() == FieldRead
			&& args.length == 0
			&& host.index.getAbstractByFullName("Any")?.getUnderlyingType().isDynamic()) {
			writeReceiverWithForwardCasts(callee.getExpressions()[0], [nodeType], pos);
			return;
		}
		if (crossGeneration && decl != null && decl.getIsEnumConstructor()) {
			final params = decl.getSignature().getArgs();
			for (i in 0...args.length)
				if (args[i].getTag() == NullValue && i < params.length)
					args[i] = args[i].withType(TyFunctionParameter.macroType(TyCallableSignature.argumentParameter(decl.getSignature(), i)));
		}
		if (crossGeneration && decl != null && !decl.getIsStatic() && callee.getTag() == FieldRead && nodeType.isAnonymous())
			nodeType = declaredResult(decl, callee.getExpressions()[0].getType(), nodeType);
		final abstractMethod = crossGeneration
			&& decl != null
			&& !decl.getIsStatic()
			&& host.index.getAbstractByFullName(decl.getOwner().getCanonicalName()) != null;
		final extensionProvider = abstractMethod ? decl.getOwner() : node.getExtensionProvider();
		// Static extension call (`using StringTools; "foo".endsWith("o")`): lower callee to
		// `FStatic(provider, method)` and prepend the receiver expression as the first argument.
		if (extensionProvider != null && decl != null && callee.getTag() == FieldRead && callee.getExpressions().length == 1) {
			final providerInfo = host.resolveNominalInfo(extensionProvider.getCanonicalName());
			if (providerInfo != null) {
				final receiver = callee.getExpressions()[0];
				writer.string("TCall");
				writer.string("TField");
				writeNominalTypeExpr(providerInfo, pos);
				writer.string("FStatic");
				writeClassRef(providerInfo);
				host.writeMethodField(writer, providerInfo, decl, [], host.declarationPosition(providerInfo));
				writeTrailer(pos, callee.getType());
				writeArguments(node, args, pos, receiver);
				writeTrailer(pos, nodeType);
				return;
			}
		}
		writer.string("TCall");
		if (decl != null && decl.getIsEnumConstructor() && (callee.getTag() == EnumValue || callee.getTag() == NameRead))
			writeEnumValue(callee, nodePosition(callee, pos), callee.getType(), decl);
		else if (callee.getTag() == FieldRead || callee.getTag() == NullSafeFieldRead)
			writeFieldRead(callee, nodePosition(callee, pos), callee.getType(), true, decl);
		else if (callee.getTag() == NameRead && decl != null)
			writeNameRead(callee, nodePosition(callee, pos), callee.getType(), decl);
		else
			writeNode(callee, pos, false);
		writeArguments(node, args, pos);
		writeTrailer(pos, nodeType);
	}

	function writeNewValue(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final exprs = node.getExpressions();
		final revealed = TyAliasExpansion.revealNonNullable(nodeType);
		final identity = revealed.getNominalIdentity();
		var info = identity == null ? null : host.resolveNominalInfo(identity.getCanonicalName());
		var params = revealed.getTypeArguments();
		// If `new` constructed a `@:multiType` abstract such as `Map<String, Int>`, select its
		// concrete storage class (`haxe.ds.StringMap<Int>`) for `TNew`'s `Ref<ClassType>`.
		if (info != null && Std.isOfType(info, TyAbstractInfo)) {
			final absInfo:TyAbstractInfo = cast info;
			if (absInfo.getMultiTypePolicy() != null) {
				switch TyMultiTypeSelection.select(host.index, revealed) {
					case Selected(plan):
						final storage = TyAliasExpansion.revealNonNullable(plan.getStorageType());
						final storageId = storage.getNominalIdentity();
						if (storageId != null) {
							info = host.resolveNominalInfo(storageId.getCanonicalName());
							params = storage.getTypeArguments();
						}
					case Ordinary | Rejected(_):
				}
			}
		}
		if (info != null && !info.getIsEnum() && !Std.isOfType(info, TyAbstractInfo)) {
			writer.string("TNew");
			writeClassRef(info);
			host.writeTypes(writer, params);
			writeArguments(node, exprs, pos);
			writeTrailer(pos, nodeType);
			return;
		}
		if (info != null) {
			// Abstract constructor (`new MyAbstract(...)`) represented as `TNew` only when class-backed;
			// otherwise emit a call to the abstract's `_new` static helper.
			writer.string("TCall");
			writer.string("TField");
			writeNominalTypeExpr(info, pos);
			writer.string("FDynamic");
			writer.string("_new");
			writeTrailer(pos, TyType.unknown());
			writeArguments(node, exprs, pos);
			writeTrailer(pos, nodeType);
			return;
		}
		final texts = node.getTexts();
		final typeName = texts.length > 0 ? texts[0] : revealed.getDisplay();
		throw new MacroTypeUnsupported("`new " + typeName + "` has no resolved class declaration for Context.typeExpr");
	}

	function writeVariableDeclaration(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final texts = node.getTexts();
		final exprs = node.getExpressions();
		final name = texts.length > 0 ? texts[0] : "";
		final bindings = node.getLocalBindings();
		final binding = bindings.length > 0 ? bindings[0] : null;
		final varType = binding != null ? binding.getType() : (exprs.length > 0 ? exprs[0].getType() : nodeType);
		writer.string("TVar");
		writeTVar(name, varType, binding, node.getVariableIsStatic());
		if (exprs.length > 0)
			writeNode(exprs[0], pos, false);
		else
			writer.absent();
		writeTrailer(pos, TyType.fromHintText("Void"));
	}

	function writeSourceFunction(node:TypedExpr, pos:Position, nodeType:TyType, isRoot:Bool):Void {
		final facts = node.getSourceFunction();
		final exprs = node.getExpressions();
		final body = exprs[0];
		final controlTarget = node.getControlTarget();
		if (controlTarget != null
			&& StringTools.startsWith(controlTarget.getSourceIdentity(), "enum-ctor-eta:")
			&& body != null
			&& body.getTag() == ReturnExpr
			&& body.getExpressions().length == 1) {
			final call = body.getExpressions()[0];
			final decl = call.getDeclaration();
			if (decl != null && decl.getIsEnumConstructor()) {
				final owner = host.resolveNominalInfo(decl.getOwner().getCanonicalName());
				if (owner != null) {
					final ctorIndex = findEnumConstructorIndex(owner, decl.getSignature().getName());
					if (ctorIndex >= 0) {
						writer.string("TField");
						writeNominalTypeExpr(owner, pos);
						writeEnumFieldAccess(owner, ctorIndex);
						writeTrailer(pos, nodeType);
						return;
					}
				}
			}
		}
		final defaults = exprs.slice(1);
		final argNames = facts == null ? node.getTexts() : facts.getArguments();
		final declaredName = facts == null ? null : facts.getDeclaredName();
		final defaultIndexes = facts == null ? [] : facts.getDefaultParameterIndexes();
		final sigParams = facts == null ? [] : facts.getSignature().getParameters();
		final isArrow = facts != null && facts.getKind() == HxSourceFunction.HxSourceFunctionKind.Arrow;
		final bindings = node.getLocalBindings();
		final hasNamedBinding = declaredName != null && bindings.length > argNames.length;
		final paramBindings = hasNamedBinding ? bindings.slice(1) : bindings;
		final fnType = TyAliasExpansion.revealNonNullable(nodeType);
		final paramTypes = fnType.isFunction() ? fnType.getFunctionArguments() : [];
		final retType = fnType.isFunction() && fnType.getFunctionReturn() != null ? fnType.getFunctionReturn() : TyType.unknown();

		function writeTFunctionBody():Void {
			writer.string("TFunction");
			writer.count(argNames.length);
			for (index in 0...argNames.length) {
				final binding = index < paramBindings.length ? paramBindings[index] : null;
				final paramType = binding != null ? binding.getType() : (index < paramTypes.length ? paramTypes[index] : TyType.unknown());
				writeTVar(argNames[index], paramType, binding,
					false, isRoot && methodParameters != null && index < methodParameters.length ? methodParameters[index] : null);
				final defaultSlot = defaultIndexes.indexOf(index);
				if (defaultSlot >= 0 && defaultSlot < defaults.length) {
					writeNode(defaults[defaultSlot], pos, false);
				} else if (index < sigParams.length && sigParams[index].isOptional) {
					writer.string("TConst");
					writer.string("TNull");
					writeTrailer(pos, paramType);
				} else {
					writer.absent();
				}
			}
			host.writeType(writer, retType);
			writeFunctionBody(body, retType, pos, isArrow);
			writeTrailer(pos, nodeType);
		}

		if (declaredName != null && facts != null && facts.getPlacement() == HxSourceFunction.HxSourceFunctionPlacement.Declaration) {
			final fnBinding = hasNamedBinding ? bindings[0] : null;
			writer.string("TVar");
			writeTVar(declaredName, nodeType, fnBinding, false);
			writeTFunctionBody();
			writeTrailer(pos, TyType.fromHintText("Void"));
		} else {
			writeTFunctionBody();
		}
	}

	function writeLambda(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final argNames = node.getTexts();
		final bindings = node.getLocalBindings();
		final body = node.getExpressions()[0];
		final fnType = TyAliasExpansion.revealNonNullable(nodeType);
		final paramTypes = fnType.isFunction() ? fnType.getFunctionArguments() : [];
		final retType = fnType.isFunction() && fnType.getFunctionReturn() != null ? fnType.getFunctionReturn() : TyType.unknown();
		writer.string("TFunction");
		writer.count(argNames.length);
		for (index in 0...argNames.length) {
			final binding = index < bindings.length ? bindings[index] : null;
			final paramType = binding != null ? binding.getType() : (index < paramTypes.length ? paramTypes[index] : TyType.unknown());
			writeTVar(argNames[index], paramType, binding, false);
			writer.absent();
		}
		host.writeType(writer, retType);
		writeFunctionBody(body, retType, pos, true);
		writeTrailer(pos, nodeType);
	}

	/** Generated functions have a block even for one expression. Pre-generation macros still see the original body. */
	function writeFunctionBody(body:TypedExpr, retType:TyType, pos:Position, arrow:Bool):Void {
		final value = arrow
			&& !isAlreadyStatementOrReturnBody(body)
			&& !retType.isVoid()
			&& !retType.isNoNormalCompletion() ? TypedExpr.returnExpr(body, TyType.noNormalCompletion(), body.getPosition()) : body;
		if (generationPhase && !value.getTag().match(Block | SourceGroup | ControlRegion))
			writeBlock([value], nodePosition(body, pos), value.getType());
		else
			writeNode(value, pos, false);
	}

	/** Unwrap metadata/untyped wrappers when checking whether a body already ends in a block or return. */
	static function isAlreadyStatementOrReturnBody(node:TypedExpr):Bool {
		var current = node;
		while (current != null) {
			switch current.getTag() {
				case Metadata | Untyped:
					final exprs = current.getExpressions();
					if (exprs.length == 0)
						return false;
					current = exprs[0];
				case Block | SourceGroup | ControlRegion | ReturnExpr | ThrowExpr:
					return true;
				case _:
					return false;
			}
		}
		return false;
	}

	function writeForLoop(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final texts = node.getTexts();
		final exprs = node.getExpressions();
		final bindings = node.getLocalBindings();
		final name = texts.length > 0 ? texts[0] : "_";
		final binding = bindings.length > 0 ? bindings[0] : null;
		final varType = binding != null ? binding.getType() : TyType.unknown();
		writer.string("TFor");
		writeTVar(name, varType, binding, false);
		writeNode(exprs[0], pos, false);
		writeNode(exprs[1], pos, false);
		writeTrailer(pos, nodeType);
	}

	function returnedEnumSwitch(node:TypedExpr):Null<TypedExpr> {
		if (!generationPhase || crossGeneration || node.getTag() != ReturnExpr)
			return null;
		final children = node.getExpressions();
		return children.length == 1 && enumOwner(children[0]) != null ? children[0] : null;
	}

	function enumOwner(node:TypedExpr):Null<TyNominalInfo> {
		if (preserveRawSwitch || !node.getTag().match(SwitchExpr | ControlSwitch))
			return null;
		final identity = TyAliasExpansion.revealNonNullable(node.getExpressions()[0].getType()).getNominalIdentity();
		final owner = identity == null ? null : host.resolveNominalInfo(identity.getCanonicalName());
		return owner != null && owner.getIsEnum() ? owner : null;
	}

	function writeSwitch(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final owner = enumOwner(node);
		if (owner != null) {
			if (MacroEnumSwitch.subject(node).getTag() == LocalRead)
				writeEnumSwitch(node, owner, pos, nodeType);
			else
				writeBlock([node], pos, nodeType);
			return;
		}
		final scrutinee = node.getExpressions()[0];
		final patterns = node.getPatterns();
		final branches = node.getSwitchBranches();
		final cases = new Array<{patterns:Array<HxSwitchPattern>, body:TypedExpr}>();
		var defaultBranch:Null<TypedExpr> = null;
		if (patterns.length != branches.length)
			throw new MacroTypeUnsupported("inconsistent switch patterns and branches");
		for (index in 0...patterns.length) {
			final pat = patterns[index];
			final body = branches[index];
			if (isDefaultSwitchPattern(pat) && defaultBranch == null) {
				defaultBranch = body;
			} else {
				cases.push({patterns: flattenOrPatterns(pat), body: body});
			}
		}
		writer.string("TSwitch");
		writeNode(scrutinee, pos, false);
		writer.count(cases.length);
		for (entry in cases) {
			writer.count(entry.patterns.length);
			for (pat in entry.patterns)
				writeSwitchPatternExpr(pat, scrutinee.getType(), pos);
			writeNode(entry.body, pos, false);
		}
		if (defaultBranch != null)
			writeNode(defaultBranch, pos, false);
		else
			writer.absent();
		writeTrailer(pos, nodeType);
	}

	static function isSingleConstructorEnum(owner:TyNominalInfo):Bool {
		final enumDecl = owner.getEnumDeclaration();
		return enumDecl != null && enumDecl.getConstructors().length == 1;
	}

	/** Integer discriminants and payload projections refer to the same local and selected constructor. */
	function writeEnumSwitch(node:TypedExpr, owner:TyNominalInfo, pos:Position, nodeType:TyType, flattenSingleCtorBlock:Bool = false):Void {
		final input = MacroEnumSwitch.subject(node);
		final arms = enumSwitch.arms(node, owner);
		final intType = TyType.fromHintText("Int");
		final enumDecl = owner.getEnumDeclaration();
		final totalConstructors = enumDecl == null ? 0 : enumDecl.getConstructors().length;
		final allCovered = totalConstructors > 0 && arms.cases.length == totalConstructors;
		final otherwise = allCovered ? null : arms.otherwise;
		if (totalConstructors == 1 && arms.cases.length == 1) {
			final arm = arms.cases[0];
			if (flattenSingleCtorBlock && arm.payload.length == 0) {
				writer.string("TBlock");
				writer.count(1);
				writeArmBody(arm.body, pos);
				writeTrailer(pos, nodeType);
			} else {
				writeEnumArmBody(arm, input, owner, pos, flattenSingleCtorBlock ? nodeType : null);
			}
			return;
		}
		if (arms.cases.length == 1) {
			final arm = arms.cases[0];
			final boolType = TyType.fromHintText("Bool");
			final omitOtherwise = otherwise == null || (generationPhase && isEmptyBlock(otherwise));
			writer.string("TIf");
			writer.string("TParenthesis");
			writer.string("TBinop");
			writer.binop(OpEq);
			writer.string("TEnumIndex");
			writeNode(input, pos, false);
			writeTrailer(pos, intType);
			writeNode(TypedExpr.intLiteral(arm.index, intType, node.getPosition()), pos, false);
			writeTrailer(pos, boolType);
			writeTrailer(pos, boolType);
			writeEnumArmBody(arm, input, owner, pos);
			if (omitOtherwise)
				writer.absent();
			else
				writeArmBody(otherwise, pos);
			writeTrailer(pos, omitOtherwise ? TyType.fromHintText("Void") : nodeType);
			return;
		}
		final exhaustive = otherwise == null && (allCovered || node.getSwitchHasExhaustiveCoverage());
		writer.string("TSwitch");
		writer.string("TParenthesis");
		if (exhaustive) {
			writer.string("TMeta");
			writer.metadataEntry({name: ":exhaustive", params: [], pos: pos});
		}
		writer.string("TEnumIndex");
		writeNode(input, pos, false);
		writeTrailer(pos, intType);
		if (exhaustive)
			writeTrailer(pos, intType);
		writeTrailer(pos, intType);
		writer.count(arms.cases.length);
		for (arm in arms.cases) {
			writer.count(1);
			writeNode(TypedExpr.intLiteral(arm.index, intType, node.getPosition()), pos, false);
			writeEnumArmBody(arm, input, owner, pos);
		}
		if (otherwise == null)
			writer.absent();
		else
			writeArmBody(otherwise, pos);
		writeTrailer(pos, nodeType);
	}

	function writeEnumArmBody(arm:{final index:Int; final payload:Array<{slot:Int, binding:TyLocalBinding}>; final body:TypedExpr;}, input:TypedExpr,
			owner:TyNominalInfo, pos:Position, ?overrideBlockType:TyType):Void {
		if (arm.payload.length == 0) {
			writeArmBody(arm.body, pos);
			return;
		}
		final rawBody = arm.body.getTag() == SourceGroup ? arm.body.getExpressions() : [arm.body];
		final body = normalizeBlockChildren(rawBody);
		final at = nodePosition(arm.body, pos);
		writer.string("TBlock");
		final declarations = new Array<TypedExpr>();
		final slots = [
			for (item in arm.payload) {
				final local = item.binding;
				if (crossGeneration && local.getKind() != CompilerTemporary) {
					final slot = enumSwitch.payload(local.getType(), declarations.length);
					final read = TypedExpr.localRead(slot.getSourceName(), slot.getType(), arm.body.getPosition(), slot);
					declarations.push(TypedExpr.temporary(local.getSourceName(), "", read, TyType.fromHintText("Void"), arm.body.getPosition(), local));
					slot;
				} else local;
			}
		];
		writer.count(slots.length + (declarations.length > 0 ? 1 : body.length));
		for (i in 0...slots.length) {
			final item = arm.payload[i];
			final binding = slots[i];
			writer.string("TVar");
			writeTVar(binding.getSourceName(), binding.getType(), binding, false);
			writer.string("TEnumParameter");
			writeNode(input, at, false);
			host.writeEnumConstructorField(writer, owner, arm.index);
			writer.int(item.slot);
			writeTrailer(at, binding.getType());
			writeTrailer(at, TyType.fromHintText("Void"));
		}
		if (declarations.length > 0)
			writeBlock(declarations.concat(body), at, arm.body.getType());
		else
			for (child in body)
				writeNode(child, at, false);
		writeTrailer(at, overrideBlockType != null ? overrideBlockType : arm.body.getType());
	}

	static function isEmptyBlock(node:TypedExpr):Bool
		return node.getTag().match(Block | SourceGroup) && node.getExpressions().length == 0;

	static function hasEmptySwitchDefault(node:TypedExpr):Bool {
		if (!node.getTag().match(SwitchExpr | ControlSwitch))
			return false;
		final patterns = node.getPatterns();
		final branches = node.getSwitchBranches();
		if (patterns.length == 0 || patterns.length != branches.length)
			return false;
		final last = patterns.length - 1;
		return isDefaultSwitchPattern(patterns[last]) && isEmptyBlock(branches[last]);
	}

	function writeArmBody(body:TypedExpr, pos:Position):Void {
		final children = body.getExpressions();
		writeNode(body.getTag() == SourceGroup && children.length == 1 ? children[0] : body, pos, false);
	}

	function writeTry(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final catches = node.getSourceCatches();
		final bodies = node.getExpressions();
		final bindings = node.getLocalBindings();
		writer.string("TTry");
		writeNode(bodies[0], pos, false);
		writer.count(catches.length);
		for (index in 0...catches.length) {
			final entry = catches[index];
			final binding = index < bindings.length ? bindings[index] : null;
			final catchType = binding != null ? binding.getType() : TyType.fromHintText("Dynamic");
			writeTVar(entry.getName(), catchType, binding, false);
			writeNode(bodies[index + 1], pos, false);
		}
		writeTrailer(pos, nodeType);
	}

	function writeCast(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final exprs = node.getExpressions();
		final texts = node.getTexts();
		final hint = texts.length > 0 ? StringTools.trim(texts[0]) : "";
		writer.string("TCast");
		writeNode(exprs[0], pos, false);
		if (hint.length == 0 || node.isRepresentationPreservingCast()) {
			writer.absent();
		} else {
			writeOptionalModuleTypeForTyType(nodeType);
		}
		writeTrailer(pos, nodeType);
	}

	function writeMetadata(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final texts = node.getTexts();
		final exprs = node.getExpressions();
		final rawName = texts.length > 0 ? texts[0] : "";
		final rawArgs = texts.length > 1 ? StringTools.trim(texts[1]) : "";
		final entryName = StringTools.startsWith(rawName, "@") ? rawName.substr(1) : rawName;
		final entryText = "@" + entryName + (rawArgs.length > 0 ? "(" + rawArgs + ")" : "");
		final parsed = try {
			MacroBuildFieldsExport.parseMetadataEntries([entryText], pos);
		} catch (_:MacroContextExportError) {
			[{name: entryName, params: [], pos: pos}];
		} catch (_:String) {
			[{name: entryName, params: [], pos: pos}];
		};
		final metaEntry:MetadataEntry = parsed.length > 0 ? parsed[0] : {name: entryName, params: [], pos: pos};
		writer.string("TMeta");
		writer.metadataEntry(metaEntry);
		writeNode(exprs[0], pos, false);
		writeTrailer(pos, nodeType);
	}

	function writeSourceForComprehension(loopNode:TypedExpr, pos:Position, nodeType:TyType):Void {
		final loopTexts = loopNode.getTexts();
		final loopExprs = loopNode.getExpressions();
		final loopBindings = loopNode.getLocalBindings();
		final name = loopTexts.length > 0 ? loopTexts[0] : "_";
		final binding = loopBindings.length > 0 ? loopBindings[0] : null;
		final varType = binding != null ? binding.getType() : TyType.unknown();
		final iterable = loopExprs[0];
		final body = loopExprs[1];
		final accName = "__hxhx_comp_" + (nextCompId++);
		writer.string("TBlock");
		writer.count(3);
		writer.string("TVar");
		writeTVar(accName, nodeType, null, false);
		writer.string("TArrayDecl");
		writer.count(0);
		writeTrailer(pos, nodeType);
		writeTrailer(pos, TyType.fromHintText("Void"));
		writer.string("TFor");
		writeTVar(name, varType, binding, false);
		writeNode(iterable, pos, false);
		if ((body.getTag() == SourceIf || body.getTag() == ControlBranch) && body.getExpressions().length == 2) {
			writer.string("TIf");
			writeNode(body.getExpressions()[0], pos, false);
			writeCompPush(accName, nodeType, body.getExpressions()[1], pos);
			writer.absent();
			writeTrailer(pos, TyType.fromHintText("Void"));
		} else {
			writeCompPush(accName, nodeType, body, pos);
		}
		writeTrailer(pos, TyType.fromHintText("Void"));
		writer.string("TLocal");
		writeTVar(accName, nodeType, null, false);
		writeTrailer(pos, nodeType);
		writeTrailer(pos, nodeType);
	}

	function writeArrayComprehension(node:TypedExpr, pos:Position, nodeType:TyType):Void {
		final texts = node.getTexts();
		final exprs = node.getExpressions();
		final bindings = node.getLocalBindings();
		final hasGuard = node.getBoolValue();
		final iterable = exprs[0];
		final guard = hasGuard && exprs.length >= 3 ? exprs[1] : null;
		final valueExpr = hasGuard && exprs.length >= 3 ? exprs[2] : exprs[1];
		final name = texts.length > 0 ? texts[0] : "_";
		final binding = bindings.length > 0 ? bindings[0] : null;
		final varType = binding != null ? binding.getType() : TyType.unknown();
		final accName = "__hxhx_comp_" + (nextCompId++);
		writer.string("TBlock");
		writer.count(3);
		// var __hxhx_comp = [];
		writer.string("TVar");
		writeTVar(accName, nodeType, null, false);
		writer.string("TArrayDecl");
		writer.count(0);
		writeTrailer(pos, nodeType);
		writeTrailer(pos, TyType.fromHintText("Void"));
		// for (name in iterable) [if (guard)] __hxhx_comp.push(value);
		writer.string("TFor");
		writeTVar(name, varType, binding, false);
		writeNode(iterable, pos, false);
		if (guard != null) {
			writer.string("TIf");
			writeNode(guard, pos, false);
			writeCompPush(accName, nodeType, valueExpr, pos);
			writer.absent();
			writeTrailer(pos, TyType.fromHintText("Void"));
		} else {
			writeCompPush(accName, nodeType, valueExpr, pos);
		}
		writeTrailer(pos, TyType.fromHintText("Void"));
		// __hxhx_comp
		writer.string("TLocal");
		writeTVar(accName, nodeType, null, false);
		writeTrailer(pos, nodeType);
		writeTrailer(pos, nodeType);
	}

	function writeCompPush(accName:String, accType:TyType, valueExpr:TypedExpr, pos:Position):Void {
		writer.string("TCall");
		writer.string("TField");
		writer.string("TLocal");
		writeTVar(accName, accType, null, false);
		writeTrailer(pos, accType);
		writer.string("FDynamic");
		writer.string("push");
		writeTrailer(pos, TyType.unknown());
		writeNodeList([valueExpr], pos);
		writeTrailer(pos, TyType.fromHintText("Int"));
	}

	function writeSwitchPatternExpr(pat:HxSwitchPattern, scrutineeType:TyType, pos:Position):Void {
		switch pat {
			case PNull:
				writer.string("TConst");
				writer.string("TNull");
				writeTrailer(pos, scrutineeType);
			case PBool(value):
				writer.string("TConst");
				writer.string("TBool");
				writer.bool(value);
				writeTrailer(pos, TyType.fromHintText("Bool"));
			case PInt(value, _):
				writer.string("TConst");
				writer.string("TInt");
				writer.int(value);
				writeTrailer(pos, TyType.fromHintText("Int"));
			case PFloat(text):
				writer.string("TConst");
				writer.string("TFloat");
				writer.string(text);
				writeTrailer(pos, TyType.fromHintText("Float"));
			case PString(value):
				writer.string("TConst");
				writer.string("TString");
				writer.string(value);
				writeTrailer(pos, TyType.fromHintText("String"));
			case PEnumValue(name, _) if (preserveRawSwitch):
				final revealed = TyAliasExpansion.revealNonNullable(scrutineeType);
				final identity = revealed.getNominalIdentity();
				final owner = identity == null ? null : host.resolveNominalInfo(identity.getCanonicalName());
				if (owner != null && owner.getIsEnum()) {
					final ctorIndex = findEnumConstructorIndex(owner, name);
					if (ctorIndex >= 0) {
						writer.string("TField");
						writeNominalTypeExpr(owner, pos);
						writeEnumFieldAccess(owner, ctorIndex);
						writeTrailer(pos, scrutineeType);
						return;
					}
				}
				writer.string("TIdent");
				writer.string(name);
				writeTrailer(pos, scrutineeType);
			case PBind(name) if (preserveRawSwitch):
				writer.string("TIdent");
				writer.string(name);
				writeTrailer(pos, scrutineeType);
			case _ if (preserveRawSwitch):
				writer.string("TIdent");
				writer.string("_");
				writeTrailer(pos, scrutineeType);
			case _:
				throw new MacroTypeUnsupported("unsupported switch pattern " + Type.enumConstructor(pat));
		}
	}

	static function isDefaultSwitchPattern(pat:HxSwitchPattern):Bool {
		return switch pat {
			case PWildcard: true;
			case _: false;
		};
	}

	static function flattenOrPatterns(pat:HxSwitchPattern):Array<HxSwitchPattern> {
		return switch pat {
			case POr(items, _):
				final out = new Array<HxSwitchPattern>();
				for (item in items)
					for (flat in flattenOrPatterns(item))
						out.push(flat);
				out;
			case _: [pat];
		};
	}

	function writeNominalTypeExpr(info:TyNominalInfo, pos:Position):Void {
		writer.string("TTypeExpr");
		final nominal = host.nominalTypeOf(info);
		if (Std.isOfType(info, TyAbstractInfo)) {
			writer.string("TAbstract");
			writeAbstractRef(info);
			writeTrailer(pos, nominal);
			return;
		} else if (info.getIsEnum()) {
			writer.string("TEnumDecl");
			writeEnumRef(info);
		} else {
			writer.string("TClassDecl");
			writeClassRef(info);
		}
		// The receiver is the class or enum object, just as for a qualified RuntimeTypeValue.
		writeTrailer(pos, TyType.nominal(new TyNominalTypeId(info.getIsEnum() ? "Enum" : "Class"), [nominal]));
	}

	function writeRuntimeTargetModuleType(target:TypedRuntimeTypeTarget):Void {
		final declId = target.getDeclarationIdentity();
		if (declId != null) {
			final info = host.resolveNominalInfo(declId.getCanonicalName());
			if (info != null) {
				if (Std.isOfType(info, TyAbstractInfo)) {
					writer.string("TAbstract");
					writeAbstractRef(info);
					return;
				}
				if (info.getIsEnum()) {
					writer.string("TEnumDecl");
					writeEnumRef(info);
					return;
				}
				writer.string("TClassDecl");
				writeClassRef(info);
				return;
			}
		}
		final name = target.getSourceSpelling();
		if (name == "String") {
			writer.string("TClassDecl");
			host.writeRef(writer, MacroTypeHandles.issue("primitive:String", Primitive("String", host.resolveNominalInfo("String"))), "String");
		} else {
			writer.string("TAbstract");
			host.writeRef(writer, MacroTypeHandles.issue("primitive:" + name, Primitive(name, host.index.getByFullName(name))), name);
		}
	}

	function writeOptionalModuleTypeForTyType(type:TyType):Void {
		if (type.isNullable()) {
			writeOptionalModuleTypeForTyType(type.unwrapNull());
			return;
		}
		final alias = type.getAliasDefinition();
		if (alias != null) {
			writer.string("TTypeDecl");
			host.writeRef(writer, MacroTypeHandles.issue("typedef:" + alias.getCanonicalName(), Alias(alias)), host.aliasLabel(alias));
			return;
		}
		if (type.isPrimitive()) {
			final name = type.getDisplay();
			writer.string(name == "String" ? "TClassDecl" : "TAbstract");
			final primitiveInfo = name == "String" ? host.resolveNominalInfo("String") : host.index.getByFullName(name);
			host.writeRef(writer, MacroTypeHandles.issue("primitive:" + name, Primitive(name, primitiveInfo)), name);
			return;
		}
		final identity = type.getNominalIdentity();
		if (identity != null) {
			final info = host.resolveNominalInfo(identity.getCanonicalName());
			if (info != null) {
				if (Std.isOfType(info, TyAbstractInfo)) {
					writer.string("TAbstract");
					writeAbstractRef(info);
					return;
				}
				if (info.getIsEnum()) {
					writer.string("TEnumDecl");
					writeEnumRef(info);
					return;
				}
				writer.string("TClassDecl");
				writeClassRef(info);
				return;
			}
		}
		writer.absent();
	}

	function writeEnumFieldAccess(owner:TyNominalInfo, ctorIndex:Int):Void {
		writer.string("FEnum");
		writeEnumRef(owner);
		host.writeEnumConstructorField(writer, owner, ctorIndex);
	}

	static function findEnumConstructorIndex(owner:TyNominalInfo, name:String):Int {
		final declaration = owner.getEnumDeclaration();
		if (declaration == null)
			return -1;
		final constructors = declaration.getConstructors();
		for (index in 0...constructors.length)
			if (constructors[index].name == name)
				return index;
		return -1;
	}

	static function findAnonymousField(anonType:TyType, name:String):Null<TyAnonymousField> {
		for (field in anonType.getAnonymousFields())
			if (field.name == name)
				return field;
		return null;
	}

	function writeClassRef(info:TyNominalInfo):Void {
		if (Std.isOfType(info, TyAbstractInfo)) {
			final absInfo:TyAbstractInfo = cast info;
			host.writeRef(writer, MacroTypeHandles.issue("abstract-impl:" + info.getFullName(), AbstractImpl(absInfo)), host.nominalLabel(info) + "_Impl_");
			return;
		}
		host.writeRef(writer, MacroTypeHandles.issue("nominal:" + info.getFullName(), Nominal(info)), host.nominalLabel(info));
	}

	function writeClassRefOrPrimitive(info:Null<TyNominalInfo>, primitiveName:Null<String>):Void {
		if (info != null)
			writeClassRef(info);
		else {
			final name = primitiveName == null ? "String" : primitiveName;
			host.writeRef(writer, MacroTypeHandles.issue("primitive:" + name, Primitive(name, null)), name);
		}
	}

	function writeEnumRef(info:TyNominalInfo):Void
		host.writeRef(writer, MacroTypeHandles.issue("nominal:" + info.getFullName(), Nominal(info)), host.nominalLabel(info));

	function writeAbstractRef(info:TyNominalInfo):Void
		host.writeRef(writer, MacroTypeHandles.issue("nominal:" + info.getFullName(), Nominal(info)), host.nominalLabel(info));

	function writeSyntheticClassField(name:String, fieldType:TyType, isMethod:Bool, pos:Position):Void {
		writer.string(name);
		host.writeType(writer, fieldType);
		writer.bool(true);
		writer.bool(false);
		writer.bool(false);
		writer.bool(false);
		writer.count(0);
		writer.optionalMetadata([]);
		if (isMethod) {
			writer.string("FMethod");
			writer.string("MethNormal");
		} else {
			writer.string("FVar");
			writer.string("AccNormal");
			writer.string("AccNormal");
		}
		writer.position(pos);
		writer.absent();
		writer.absent();
	}

	function writeSyntheticIdent(name:String, type:TyType, pos:Position):Void {
		writer.string("TIdent");
		writer.string(name);
		writeTrailer(pos, type);
	}

	function writeTVar(name:String, type:TyType, binding:Null<TyLocalBinding>, isStatic:Bool, ?metadata:Metadata, read:Bool = false):Void {
		var localKey = binding != null ? "binding:" + binding.getIdentity().getCanonicalKey() : "name:" + name;
		// A decision tree may copy a case into several disjoint arms. Each declaration
		// starts a fresh TVar. Its reads, including closure captures, use the current
		// copy. References to bindings declared outside the arm keep their original ID.
		if (crossGeneration && binding != null) {
			var copy = declarationCopies.get(localKey) ?? 0;
			if (!read)
				declarationCopies.set(localKey, ++copy);
			if (copy > 1)
				localKey = "copy:" + copy + ":" + localKey;
		}
		final id = if (scopeKey != null) {
			MacroState.internLocalTVarId(scopeKey + "::" + localKey);
		} else if (varIdsByKey.exists(localKey)) {
			varIdsByKey.get(localKey);
		} else {
			final allocated = MacroState.allocateLocalTVarId();
			varIdsByKey.set(localKey, allocated);
			allocated;
		};
		writer.int(id);
		writer.string(generationPhase && binding != null && binding.inlineName != null ? binding.inlineName : name == null ? "" : name);
		host.writeType(writer, type);
		writer.bool(binding != null && captured.exists(binding.getIdentity().getCanonicalKey()));
		writer.bool(isStatic);
		writer.optionalMetadata(metadata);
	}

	function writeTrailer(pos:Position, type:TyType):Void {
		writer.position(pos);
		host.writeType(writer, type);
	}

	function nodePosition(node:TypedExpr, fallback:Position):Position {
		final raw = node.getPosition();
		if (raw == null || !MacroSyntaxPositions.isKnown(raw))
			return fallback;
		return host.positionOf(host.callFile, raw);
	}

	static function formatFloat(value:Float):String {
		final raw = Std.string(value);
		if (raw.indexOf(".") >= 0 || raw.indexOf("e") >= 0 || raw.indexOf("E") >= 0)
			return raw;
		return raw + ".0";
	}

	static function parseBinop(op:String):Binop {
		return switch op {
			case "+": OpAdd;
			case "*": OpMult;
			case "/": OpDiv;
			case "-": OpSub;
			case "=": OpAssign;
			case "==": OpEq;
			case "!=": OpNotEq;
			case ">": OpGt;
			case ">=": OpGte;
			case "<": OpLt;
			case "<=": OpLte;
			case "&": OpAnd;
			case "|": OpOr;
			case "^": OpXor;
			case "&&": OpBoolAnd;
			case "||": OpBoolOr;
			case "<<": OpShl;
			case ">>": OpShr;
			case ">>>": OpUShr;
			case "%": OpMod;
			case "...": OpInterval;
			case "=>": OpArrow;
			case "in": OpIn;
			case "??": OpNullCoal;
			case _: throw new MacroTypeUnsupported("unsupported binary operator `" + op + "` in Context.typeExpr");
		};
	}

	static function parseCompoundBinop(op:String):Binop {
		return switch op {
			case "+=": OpAssignOp(OpAdd);
			case "-=": OpAssignOp(OpSub);
			case "*=": OpAssignOp(OpMult);
			case "/=": OpAssignOp(OpDiv);
			case "%=": OpAssignOp(OpMod);
			case "&=": OpAssignOp(OpAnd);
			case "|=": OpAssignOp(OpOr);
			case "^=": OpAssignOp(OpXor);
			case "<<=": OpAssignOp(OpShl);
			case ">>=": OpAssignOp(OpShr);
			case ">>>=": OpAssignOp(OpUShr);
			case "&&=": OpAssignOp(OpBoolAnd);
			case "||=": OpAssignOp(OpBoolOr);
			case "??=": OpAssignOp(OpNullCoal);
			case _: throw new MacroTypeUnsupported("unsupported compound assignment operator `" + op + "` in Context.typeExpr");
		};
	}

	static function convertUnop(op:Null<HxUnaryOperator>):Unop {
		if (op == null)
			return OpNot;
		return switch op {
			case Increment: OpIncrement;
			case Decrement: OpDecrement;
			case LogicalNot: OpNot;
			case Negate: OpNeg;
			case BitwiseNot: OpNegBits;
		};
	}
}
