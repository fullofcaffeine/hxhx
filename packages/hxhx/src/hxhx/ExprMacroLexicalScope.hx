package hxhx;

import TyMacroCallSiteScope.TyMacroCallSiteOwner;
import TyMacroCallSiteScope.TyMacroScopeFrame;
import hxhx.ExprMacroDeclarationSelector.ExprMacroSelectionScope;

/** One source boundary whose names or recursive syntax this pass cannot prove. */
typedef ExprMacroLexicalGap = {
	final filePath:String;
	final reason:String;
}

private enum LexicalScopeFrameNode {
	RootStatements(statements:Array<HxStmt>);
	BlockStatements(statements:Array<HxStmt>);
	ExprBlock(expressions:Array<HxExpr>);
	ExprPrefix(expressions:Array<HxExpr>);
	Fixed(frame:TyMacroScopeFrame);
	NoFrame;
}

/**
	Own source-visible names and lightweight parent-linked prefix frames while syntax is
	traversed before typing.

	A child copies definition-time visibility and links to its parent frame node. Declarations
	and already-rewritten sibling statements/expressions are appended AFTER visiting each node
	so a local variable is never visible in its own initializer. Freezing the chain via
	`snapshotCallSite()` happens lazily only when a macro call is selected (or when receiver
	inference runs for instance / `@:resolve` macro dispatch).
	Children share one request-owned gap list. Unmodeled syntax invalidates the local visibility
	proof without changing the existing text adapter's traversal.
**/
class ExprMacroLexicalScope {
	final names:Array<String>;
	final gaps:Array<ExprMacroLexicalGap>;
	var unavailableReason:Null<String>;
	final isStaticContext:Bool;
	final owner:Null<TyMacroCallSiteOwner>;
	final parent:Null<ExprMacroLexicalScope>;
	final frameNode:LexicalScopeFrameNode;

	public function new(isStaticContext:Bool, names:Array<String>, gaps:Array<ExprMacroLexicalGap>, ?unavailableReason:String, ?owner:TyMacroCallSiteOwner,
			?parent:ExprMacroLexicalScope, ?frameNode:LexicalScopeFrameNode) {
		this.isStaticContext = isStaticContext;
		this.names = names.copy();
		this.gaps = gaps;
		this.unavailableReason = unavailableReason;
		this.owner = owner;
		this.parent = parent;
		this.frameNode = if (frameNode != null) {
			frameNode;
		} else {
			switch owner {
				case Method(_, _, true): RootStatements([]);
				case _: NoFrame;
			};
		};
	}

	function spawn(bindings:Null<Array<String>>, frame:LexicalScopeFrameNode):ExprMacroLexicalScope
		return new ExprMacroLexicalScope(isStaticContext, names.concat(bindings == null ? [] : bindings), gaps, unavailableReason, owner, this, frame);

	public function child(?bindings:Array<String>):ExprMacroLexicalScope
		return spawn(bindings, NoFrame);

	/** Enter a statement block scope (`SBlock`, branch, or loop body) that records rewritten statements. */
	public function childStatements(?bindings:Array<String>):ExprMacroLexicalScope
		return spawn(bindings, BlockStatements([]));

	/** Enter an expression block scope (`ESourceGroup`, `EWhile`) that records rewritten expressions. */
	public function childExprBlock(?bindings:Array<String>):ExprMacroLexicalScope
		return spawn(bindings, ExprBlock([]));

	/** Record already-evaluated prefix expressions in the current lexical scope without nesting a block. */
	public function childExprPrefix(expressions:Array<HxExpr>, ?bindings:Array<String>):ExprMacroLexicalScope
		return spawn(bindings, ExprPrefix(expressions.copy()));

	/** Enter a `while` / `do-while` loop body (establishes a `Loop` control target). */
	public function childLoop():ExprMacroLexicalScope
		return spawn(null, Fixed(LoopBody));

	/** Enter a `for (name in iterable)` statement body after `iterable` has been rewritten. */
	public function childForIn(name:String, iterable:HxExpr, position:HxPos):ExprMacroLexicalScope
		return spawn([name], Fixed(ForIn(name, iterable, position)));

	/** Enter a `for (keyName => valueName in iterable)` statement body after `iterable` has been rewritten. */
	public function childForKeyValue(keyName:String, valueName:String, iterable:HxExpr, position:HxPos):ExprMacroLexicalScope
		return spawn([keyName, valueName], Fixed(ForKeyValue(keyName, valueName, iterable, position)));

	/** Enter a `catch (name:typeHint)` handler body. */
	public function childCatch(name:String, typeHint:String, position:HxPos):ExprMacroLexicalScope
		return spawn([name], Fixed(Catch(name, typeHint, position)));

	/** Enter a `switch (scrutinee) { case pattern: ... }` branch body after `scrutinee` has been rewritten. */
	public function childSwitchCase(scrutinee:HxExpr, pattern:HxSwitchPattern, position:HxPos, bindings:Array<String>):ExprMacroLexicalScope
		return spawn(bindings, Fixed(SwitchCase(scrutinee, pattern, position)));

	/** Enter an expression-level `for` loop (`ESourceFor`) body after `iterable` has been rewritten. */
	public function childSourceFor(binding:HxForBinding, iterable:HxExpr, position:HxPos):ExprMacroLexicalScope
		return spawn(HxForBinding.names(binding), Fixed(SourceFor(binding, iterable, position)));

	/** Enter a local function (`ESourceFunction`) body after its defaults have been rewritten. */
	public function childLocalFunction(facts:HxSourceFunction, defaults:Array<HxExpr>, position:HxPos):ExprMacroLexicalScope
		return spawn(facts.getArguments(), Fixed(LocalFunction(facts, defaults.copy(), position)));

	/** Enter a lambda (`ELambda`) body. */
	public function childLambda(arguments:Array<String>, signature:Null<HxLambdaSignature>, position:HxPos):ExprMacroLexicalScope
		return spawn(arguments, Fixed(Lambda(arguments.copy(), signature, position)));

	/** Enter an array comprehension (`EArrayComprehension`) guard or yield expression. */
	public function childArrayComprehension(name:String, iterable:HxExpr, guardExpr:Null<HxExpr>, position:HxPos):ExprMacroLexicalScope
		return spawn([name], Fixed(ArrayComprehension(name, iterable, guardExpr, position)));

	/** Record one already-rewritten statement into the current statement-block frame. */
	public function appendStatement(statement:HxStmt):Void {
		switch frameNode {
			case RootStatements(statements) | BlockStatements(statements):
				statements.push(statement);
			case _:
		}
	}

	/** Record one already-rewritten expression into the current expression-block frame. */
	public function appendExpression(expression:HxExpr):Void {
		switch frameNode {
			case ExprBlock(expressions) | ExprPrefix(expressions):
				expressions.push(expression);
			case _:
		}
	}

	/** Preserve old syntax traversal while preventing a declaration caller from trusting partial names. */
	public function markUnavailable(filePath:String, reason:String):Void {
		unavailableReason = reason;
		gaps.push({filePath: filePath, reason: reason});
	}

	public function declare(name:String):Void
		names.push(name);

	/**
		Freeze the current parent-linked frame chain into an immutable `TyMacroCallSiteScope`, or
		`null` when this traversal was started without an owning method or field declaration.
	**/
	public function snapshotCallSite():Null<TyMacroCallSiteScope> {
		if (owner == null)
			return null;
		final chain = new Array<ExprMacroLexicalScope>();
		var cursor:Null<ExprMacroLexicalScope> = this;
		while (cursor != null) {
			chain.push(cursor);
			cursor = cursor.parent;
		}
		chain.reverse();
		final frames = new Array<TyMacroScopeFrame>();
		for (node in chain) {
			switch node.frameNode {
				case RootStatements(statements) | BlockStatements(statements):
					if (statements.length > 0)
						frames.push(TyMacroScopeFrame.BlockStatements(statements.copy()));
				case ExprBlock(expressions):
					if (expressions.length > 0)
						frames.push(TyMacroScopeFrame.ExprBlock(expressions.copy()));
				case ExprPrefix(expressions):
					if (expressions.length > 0)
						frames.push(TyMacroScopeFrame.ExprPrefix(expressions.copy()));
				case Fixed(frame):
					frames.push(frame);
				case NoFrame:
			}
		}
		return new TyMacroCallSiteScope(owner, frames);
	}

	public function snapshot():ExprMacroSelectionScope {
		return {
			visibility: unavailableReason == null ? Known(names.copy()) : Unavailable(unavailableReason),
			isStaticContext: isStaticContext,
			snapshotCallSite: owner == null ? null : snapshotCallSite
		};
	}
}
