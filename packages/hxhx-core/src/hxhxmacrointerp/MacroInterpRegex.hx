package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** EReg exposes captures but no portable pattern getter. Retain the two
	constructor inputs so a snapshot starts with its own empty match state.
	Matching and backtracking run inside the host engine, outside VM steps.
	Unicode word classes such as \w can therefore differ on eval and Node. */
class MacroInterpRegex {
	/** Some hosts seal EReg. Keep the engine alongside its original inputs. */
	public final engine:EReg;

	final pattern:String;
	final options:String;

	public function new(pattern:String, options:String) {
		engine = new EReg(checkedPattern(pattern), options);
		this.pattern = pattern;
		this.options = options;
	}

	public static function describe(source:MacroInterpRegex):String
		return "~/" + source.pattern + "/" + source.options;

	public static function fresh(source:MacroInterpRegex):MacroInterpRegex
		return new MacroInterpRegex(source.pattern, source.options);
}

function compile(pattern:String, options:String):Value {
	for (i in 0...options.length)
		if ("gimsu".indexOf(options.charAt(i)) < 0)
			throw ThrowSignal(VString("Unsupported regexp option '" + options.charAt(i) + "'"));
	return try VEReg(new MacroInterpRegex(pattern, options)) catch (signal:MacroInterpControl) {
		throw signal;
	} catch (e:haxe.Exception) {
		throw ThrowSignal(VString("Invalid regular expression"));
	}
}

/** Eval can abort on malformed delimiters. Scan before construction,
	keeping quoted text and POSIX names opaque to the delimiter counter.
	JS needs literal escapes for the PCRE forms it cannot parse directly. */
private function checkedPattern(pattern:String):String {
	final invalid = ThrowSignal(VString("Invalid regular expression"));
	final out = new StringBuf();
	var groups = 0;
	var bracket = false;
	var i = 0;
	while (i < pattern.length) {
		final c = pattern.charAt(i++);
		switch c {
			case "\\" if (pattern.charAt(i) == "Q"):
				i++;
				while (i < pattern.length && pattern.substr(i, 2) != "\\E") {
					final literal = pattern.charAt(i++);
					if ("\\^$.*+?()[]{}|".indexOf(literal) >= 0 || (bracket && literal == "-"))
						out.add("\\");
					out.add(literal);
				}
				if (i < pattern.length)
					i += 2;
				continue;
			case "\\":
				out.add(c + pattern.charAt(i++));
				continue;
			case "[" if (bracket && pattern.charAt(i) == ":"):
				final end = pattern.indexOf(":]", i + 1);
				if (end < 0)
					throw invalid;
				final name = pattern.substring(i + 1, end);
				out.add(posixClass(name));
				i = end + 2;
				continue;
			case "]" if (bracket):
				bracket = false;
			case _ if (bracket):
			case "[":
				bracket = true;
				out.add(c);
				if (pattern.charAt(i) == "^")
					out.add(pattern.charAt(i++));
				if (pattern.charAt(i) == "]") {
					out.add("\\]");
					i++;
				}
				continue;
			case "(":
				groups++;
			case ")":
				if (--groups < 0)
					throw invalid;
			case "*" | "+" | "?" if (i == 1):
				throw invalid;
			default:
		}
		out.add(c);
	}
	if (i > pattern.length || bracket || groups != 0)
		throw invalid;
	return out.toString();
}

/** Expand the portable POSIX subset to the same ASCII ranges on every host. */
private function posixClass(name:String):String {
	return switch name {
		case "alpha": "A-Za-z";
		case "alnum": "A-Za-z0-9";
		case "lower": "a-z";
		case "upper": "A-Z";
		case "digit": "0-9";
		case "xdigit": "A-Fa-f0-9";
		case "word": "A-Za-z0-9_";
		case "ascii": "\\x00-\\x7f";
		case "blank": " \\t";
		case "cntrl": "\\x00-\\x1f\\x7f";
		case "graph": "\\x21-\\x7e";
		case "print": "\\x20-\\x7e";
		case "punct": "\\x21-\\x2f\\x3a-\\x40\\x5b-\\x60\\x7b-\\x7e";
		case "space": "\\x09-\\x0d ";
		default: throw ThrowSignal(VString("Invalid regular expression"));
	}
}

/** The eval escape set is smaller than the JS library's set. */
function escapeString(vm:VM, args:Array<Value>):Value {
	return switch args {
		case [VString(s)]:
			vm.spend(s.length);
			final out = new StringBuf();
			for (i in 0...s.length) {
				final c = s.charAt(i);
				if ("$*+.?[\\]^".indexOf(c) >= 0)
					out.add("\\");
				out.add(c);
			}
			VString(out.toString());
		default: throw new Unsupported("Expected EReg.escape string");
	}
}

/** JS reports an invalid group and a missing match with the same error.
	Check match state independently, including inside EReg.map callbacks. */
private function capture(regex:MacroInterpRegex, name:String, index:Int):Value {
	final r = regex.engine;
	final p = try r.matchedPos() catch (signal:MacroInterpControl) {
		throw signal;
	} catch (e:haxe.Exception) {
		throw ThrowSignal(VString("Invalid regex operation because no match was made"));
	}
	return switch name {
		case "matchedLeft": VString(r.matchedLeft());
		case "matchedRight": VString(r.matchedRight());
		case "matchedPos": objectValue(["pos" => VInt(p.pos), "len" => VInt(p.len)]);
		default:
			final group = try r.matched(index) catch (signal:MacroInterpControl) {
				throw signal;
			} catch (e:haxe.Exception) {
				throw ThrowSignal(VString("Invalid group"));
			}
			group == null ? VNull : VString(group);
	}
}

function method(vm:VM, receiver:Value, regex:MacroInterpRegex, name:String, args:Array<Value>):Value {
	final r = regex.engine;
	switch (args[0] ?? VNull) {
		case VString(s):
			vm.spend(s.length);
		default:
	}
	return switch args {
		case [VString(s)] if (name == "match"): VBool(r.match(s));
		case [VInt(i)] if (name == "matched"): capture(regex, name, i);
		case [] if (name == "matchedLeft" || name == "matchedRight" || name == "matchedPos"): capture(regex, name, 0);
		case [VString(s), VInt(pos)] | [VString(s), VInt(pos), VNull] if (name == "matchSub"): VBool(r.matchSub(s, pos));
		case [VString(s), VInt(pos), VInt(len)] if (name == "matchSub"): VBool(r.matchSub(s, pos, len));
		case [VString(s)] if (name == "split"): arrayValue(r.split(s).map(part -> VString(part)));
		case [VString(s), VString(by)] if (name == "replace"): VString(r.replace(s, by));
		case [VString(s), fn] if (name == "map"):
			MacroInterpMacroApi.requireCallback(fn);
			VString(r.map(s, _ -> {
				vm.spend(1);
				return switch vm.call(fn, [receiver]) {
					case VString(text): text;
					default: throw new Unsupported("EReg.map callback must return String");
				}
			}));
		default: throw new Unsupported('Invalid EReg.$name call');
	}
}
