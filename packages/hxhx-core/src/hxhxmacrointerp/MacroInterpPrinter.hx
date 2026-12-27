package hxhxmacrointerp;

import haxe.macro.Printer;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Keep only the indentation preference in the VM. A failed syntax decode
	or print cannot leave a later call inside an unfinished indentation scope. */
function create(args:Array<Value>):Value {
	return switch args {
		case [] | [VNull]: VPrinter("\t");
		case [VString(tab)]: VPrinter(tab);
		default: throw new Unsupported("Expected a printer indentation string");
	}
}

/** All syntax crosses the same bounded decoder as Context and build results. */
function print(vm:MacroTypedExprInterp, tab:String, name:String, args:Array<Value>):Value {
	final reader = new MacroInterpExprReader(vm);
	final printer = new Printer(tab);
	function expr(value:Value)
		return value == VNull ? null : reader.expr(value);
	// The JS printer leaves literal NUL bytes intact. Escape only printed
	// syntax, preserving an arbitrary separator supplied by the caller.
	function printed(text:String) {
		final result = StringTools.replace(text, "\x00", "\\x00");
		vm.spend(result.length);
		return result;
	}
	final text = switch [name, args] {
		case ["printExpr", [value]]: printer.printExpr(expr(value));
		case ["printComplexType", [ct]]: printer.printComplexType(reader.complexType(ct));
		case ["printField", [f]]: printer.printField(reader.field(f));
		case ["printTypeDefinition", [td] | [td, VNull]]: printer.printTypeDefinition(td == VNull ? null : reader.typeDefinition(td));
		case ["printTypeDefinition", [td, VBool(pack)]]: printer.printTypeDefinition(td == VNull ? null : reader.typeDefinition(td), pack);
		case ["printTypePath", [path]]: printer.printTypePath(reader.typePath(path));
		case ["printMetadata", [meta]]: printer.printMetadata(reader.metadataEntry(meta));
		case ["printExprs", [VArray(exprs), VString(sep)]]:
			vm.spend(exprs.length);
			for (_ in 1...exprs.length)
				vm.spend(sep.length);
			return VString([for (value in exprs) printed(printer.printExpr(expr(value)))].join(sep));
		default: throw new Unsupported('Unsupported Printer.$name call');
	}
	return VString(printed(text));
}
