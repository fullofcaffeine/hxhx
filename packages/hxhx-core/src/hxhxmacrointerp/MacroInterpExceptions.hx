package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpOps.render;
import hxhxmacrointerp.MacroInterpTypes.compatible;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Both standard exception classes use ordinary instance storage. A subclass
	can call super, override methods and retain its identity across handlers.
	Only interpreted throws pass through this adapter. */
function initialize(vm:VM, receiver:Value, owner:String, args:Array<Value>):Value {
	final fields = switch receiver {
		case VInstance(_, fields, _, _): fields;
		default: throw new Unsupported("Missing exception receiver");
	}
	final previous = args[1] ?? VNull;
	if (!previous.match(VNull) && !compatible(previous, VClass("haxe.Exception")))
		throw new Unsupported("Expected a previous exception");
	if (args.length == 0 || args.length > 3)
		throw new Unsupported("Invalid exception arguments");
	final message = if (owner == "haxe.ValueException") {
		fields.set("value", args[0]);
		VString(render(args[0], vm));
	} else switch args[0] {
		case VString(_) | VNull: args[0];
		default: throw new Unsupported("Expected an exception message");
	}
	fields.set("message", message);
	fields.set("previous", previous);
	final nativeValue = args[2] ?? VNull;
	fields.set("native", nativeValue.match(VNull) ? receiver : nativeValue);
	return VNull;
}

/** A caught raw value remains the native throw target. An explicitly
	constructed wrapper instead has its own identity until unwrapped. */
function box(vm:VM, value:Value):Value {
	if (compatible(value, VClass("haxe.Exception")))
		return value;
	final wrapper = instanceValue(vm.program.find("haxe.ValueException"), new haxe.ds.StringMap(), true);
	initialize(vm, wrapper, "haxe.ValueException", [value, VNull, value]);
	return wrapper;
}

/** Transparent syntax around a constructor does not turn it into a rethrow.
	An explicit native property on an ordinary instance is observable data. */
function throwValue(expr:haxe.macro.Type.TypedExpr, value:Value):Value {
	while (true) {
		switch expr.expr {
			case TParenthesis(inner) | TMeta(_, inner) | TCast(inner, null):
				expr = inner;
			case TNew(_, _, _):
				return value;
			default:
				return switch value {
					case VInstance(_, fields, _, true): fields.get("value").match(VNull) ? VNull : nativeValue(value);
					default: value;
				}
		}
	}
}

function nativeValue(value:Value):Value {
	return switch value {
		case VInstance(_, fields, _, _) if (compatible(value, VClass("haxe.Exception"))): fields.get("native") ?? value;
		default: value;
	}
}

function thrown(vm:VM, value:Value):Value {
	return compatible(value, VClass("haxe.Exception")) ? nativeValue(value) : vm.program.construct(vm, "haxe.ValueException", [value]);
}

private function invoke(vm:VM, value:Value, name:String):Value {
	final method:Value = MacroInterpAccess.read(vm, Field(value, name));
	return vm.call(method, []);
}

function payload(vm:VM, value:Value):Value {
	return compatible(value, VClass("haxe.ValueException")) ? invoke(vm, value, "unwrap") : value;
}

private function message(value:Value):Value {
	return switch value {
		case VMacroError(error): error.text;
		case VInstance(_, fields, _, _): fields.get("message") ?? VNull;
		default: throw new Unsupported("Expected an exception");
	}
}

private function previous(value:Value):Value {
	return switch value {
		case VMacroError(error): error.cause;
		case VInstance(_, fields, _, _): fields.get("previous") ?? VNull;
		default: VNull;
	}
}

/** Standalone details use the virtual string representation. A causal
	chain uses each virtual message, oldest first, without leaking host frames. */
private function details(vm:VM, value:Value):Value {
	if (previous(value).match(VNull))
		return VString("Exception: " + render(invoke(vm, value, "toString"), vm));
	final messages = [];
	while (!value.match(VNull)) {
		vm.spend(1);
		messages.push(render(invoke(vm, value, "get_message"), vm));
		value = previous(value);
	}
	messages.reverse();
	return VString("Exception: " + messages.join("\n\nNext Exception: "));
}

function member(receiver:Value, field:String):Value {
	return switch field {
		case "message": message(receiver);
		case "previous": previous(receiver);
		case "native": nativeValue(receiver);
		case "get_message": VBuiltin(field, _ -> message(receiver));
		case "toString": VNative(field, (vm, _) -> invoke(vm, receiver, "get_message"));
		case "get_previous": VBuiltin(field, _ -> previous(receiver));
		case "get_native": VBuiltin(field, _ -> nativeValue(receiver));
		case "details": VNative(field, (vm, _) -> details(vm, receiver));
		case "unwrap": VBuiltin(field, _ -> switch receiver {
				case VInstance(_, fields, _, _): fields.exists("value") ? fields.get("value") : nativeValue(receiver);
				default: receiver;
			});
		default: throw new Unsupported('Unknown exception field $field');
	}
}
