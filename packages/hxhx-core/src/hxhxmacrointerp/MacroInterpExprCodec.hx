package hxhxmacrointerp;

import haxe.macro.Expr;
import haxe.macro.PositionTools;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Limit recursive syntax paths independently of the interpreter call stack.
	This also bounds standalone conversions of cyclic records. */
function checkSyntaxDepth(depth:Int):Void {
	if (depth > 512)
		throw new Unsupported("Cyclic or deeply nested macro syntax");
}

/** Eval can run out of stack before 512 nested ExprDef calls. Allocate each
	expression record first, then fill its definition from this work list.
	The outermost call drains the list before returning any syntax to a caller.
	Each pending child retains its path depth, including enclosing types. */
class SyntaxTraversal {
	var depth = 0;
	var recursive = 0;
	var pending:Null<Array<{depth:Int, fill:() -> Void}>>;

	public function new() {}

	/** Unlike queued expressions, each nested type can hold several live
		frames for fields, parameters and list readers on the eval stack.
		Keep recursive type nesting bounded at 80 frames (deep interpreted
		control-flow frames still share the host eval stack). */
	public function enter():Void {
		if (++recursive > 80)
			throw new Unsupported("Cyclic or deeply nested macro syntax");
		checkSyntaxDepth(++depth);
	}

	public function leave():Void {
		recursive--;
		depth--;
	}

	public function schedule(fill:() -> Void):Void {
		checkSyntaxDepth(depth + 1);
		final next = {depth: depth + 1, fill: fill};
		if (pending != null) {
			pending.push(next);
			return;
		}
		final parent = depth;
		pending = [next];
		try {
			while (pending.length > 0) {
				final item = pending.pop();
				depth = item.depth;
				item.fill();
			}
		} catch (signal:MacroInterpControl) {
			pending = null;
			depth = parent;
			throw signal;
		} catch (e:haxe.Exception) {
			pending = null;
			depth = parent;
			throw e;
		}
		pending = null;
		depth = parent;
	}
}

/** PositionTools selects the compiler API in macro context and ordinary source
	records on standalone targets. A macro sees an opaque value in both cases. */
function encodePosition(pos:Position):Value {
	if (pos == null)
		throw new Unsupported("Missing Position");
	final p = PositionTools.getInfos(pos);
	return packPosition(p);
}

/** Inlined syntax shares a source span even when each node carries a
	separate opaque position. Compare coordinates only for this source test. */
function sameSpan(left:Position, right:Position):Bool {
	if (left == null || right == null)
		throw new Unsupported("Missing Position");
	final a = PositionTools.getInfos(left);
	final b = PositionTools.getInfos(right);
	return a.file == b.file && a.min == b.min && a.max == b.max;
}

function packPosition(p:MacroInterpPosInfos):Value {
	if (p == null || p.file == null)
		throw new Unsupported("Invalid position details");
	return VPosition({file: p.file, min: p.min, max: p.max});
}

function unpackPosition(v:Value):MacroInterpPosInfos {
	if (v == null)
		throw new Unsupported("Missing Position");
	return switch v {
		case VPosition({file: file, min: min, max: max}) if (file != null): {file: file, min: min, max: max};
		default: throw new Unsupported("Expected Position");
	}
}

/** Standalone quotes store source records in syntax position slots.
	Keep getPosInfos strict about opaque positions outside syntax decoding. */
function decodePosition(v:Value):Position
	return PositionTools.make(unpackPosition(v != null && v.match(VObject(_, _)) ? MacroInterpMacroApi.makePosition(v) : v));

/** Each conversion owns its recursion limits and optional expression references.
	The same readers and writers expose the component codecs for standalone use. */
function encodeExpr(expr:Expr):Value
	return new MacroInterpExprWriter().expr(expr);

function decodeExpr(value:Value):Expr
	return new MacroInterpExprReader().expr(value);

function encodeField(field:Field):Value
	return new MacroInterpExprWriter().field(field);

function decodeField(value:Value):Field
	return new MacroInterpExprReader().field(value);

function encodeTypeDefinition(td:TypeDefinition):Value
	return new MacroInterpExprWriter().typeDefinition(td);

function decodeTypeDefinition(value:Value):TypeDefinition
	return new MacroInterpExprReader().typeDefinition(value);
