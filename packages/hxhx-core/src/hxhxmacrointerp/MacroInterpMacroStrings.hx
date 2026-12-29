package hxhxmacrointerp;

import haxe.macro.Expr;
import haxe.macro.MacroStringTools;
import haxe.macro.PositionTools;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

function invoke(vm:VM, name:String, args:Array<Value>):Value {
	function path(parts:Array<Value>):Array<String> {
		vm.spend(parts.length);
		return [
			for (v in parts)
				switch v {
					case VString(s):
						s;
					default:
						throw new Unsupported("Expected a string path component");
				}
		];
	}
	return switch args {
		case [VArray(pack, _), VString(type)] if (name == "toDotPath"): VString(MacroStringTools.toDotPath(path(pack), type));
		case [VArray(parts, _)] | [VArray(parts, _), _] if (name == "toFieldExpr"):
			final p = args[1] ?? VNull;
			final e = MacroStringTools.toFieldExpr(path(parts), p.match(VNull) ? null : decodePosition(p));
			e == null ? VNull : encodeExpr(e);
		case [value] if (name == "isFormatExpr"):
			// Quoting belongs to the outer node, even for strings without splices.
			final expression = new MacroInterpExprReader(vm).expr(value);
			VBool(expression.expr.match(EConst(CString(_, SingleQuotes))));
		case [VString(s), p] if (name == "formatString"): encodeExpr(format(vm, s, unpackPosition(p)));
		default: throw new Unsupported('Invalid MacroStringTools.$name call');
	}
}

/** Literal and bare identifier spans count one byte for each doubled
	dollar. Braced expressions use source bytes, including both dollars.
	Keep the correction separate so the next literal retains its offset. */
private function format(vm:VM, s:String, p:MacroInterpPosInfos):Expr {
	vm.spend(s.length);
	var offset = p.min + 1;
	var escapedDollars = 0;
	var result:Null<Expr> = null;
	function position(min:Int, max:Int)
		return PositionTools.make({file: p.file, min: min, max: max});
	function append(e:Expr) {
		if (result == null) {
			result = e;
			return;
		}
		final left = PositionTools.getInfos(result.pos);
		final right = PositionTools.getInfos(e.pos);
		result = {expr: EBinop(OpAdd, result, e), pos: position(left.min, left.max > right.max ? left.max : right.max)};
	}
	function literal(text:String) {
		if (text.length == 0 && result != null)
			return;
		// An apostrophe in literal text occupies an extra source byte.
		for (i in 0...text.length)
			if (text.charAt(i) == "'")
				offset++;
		final from = offset;
		offset += haxe.io.Bytes.ofString(text).length;
		append({expr: EConst(CString(text, DoubleQuotes)), pos: position(from, offset)});
	}
	var i = 0;
	var mark = 0;

	while (i < s.length) {
		if (s.charAt(i++) != "$")
			continue;
		final c = s.charAt(i);
		if (c == "$") {
			literal(s.substring(mark, i));
			escapedDollars++;
			mark = ++i;
		} else if (c == "{") {
			literal(s.substring(mark, i - 1));
			final end = closingBrace(s, i);
			final source = s.substring(i + 1, end);
			offset += 2;
			final min = offset + escapedDollars;
			offset += haxe.io.Bytes.ofString(source).length;
			final span = VPosition({file: p.file, min: min, max: offset + escapedDollars});
			final parsed = MacroInterpMacroApi.invoke(vm, "haxe.macro.Context", "parse", [VString(source), span]);
			append(new MacroInterpExprReader(vm).expr(parsed));
			offset++;
			mark = i = end + 1;
		} else {
			final end = identifierEnd(s, i);
			if (end == i)
				continue;
			literal(s.substring(mark, i - 1));
			final name = s.substring(i, end);
			offset++;
			append({expr: EConst(CIdent(name)), pos: position(offset, offset + name.length)});
			offset += name.length;
			mark = i = end;
		}
	}
	literal(s.substr(mark));
	return result;
}

private function identifierEnd(s:String, start:Int):Int {
	var i = start;
	while (i < s.length) {
		final c = s.charAt(i);
		if (c == "_" || (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (i > start && c >= "0" && c <= "9"))
			i++;
		else
			break;
	}
	return i;
}

/** The compiler counts braces before parsing the splice. A quote in
	a regex literal must not change how the closing brace is found. */
private function closingBrace(s:String, open:Int):Int {
	var depth = 1;
	for (i in open + 1...s.length)
		switch s.charAt(i) {
			case "{":
				depth++;
			case "}":
				if (--depth == 0)
					return i;
			default:
		}
	throw new Unsupported("Unclosed string interpolation");
}
