package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpCollections.cursor;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Parser positions count Unicode characters in eval, including when the
	host indexes strings by UTF-16 code units. Keep only immutable diagnostics. */
typedef ParseError = {
	final xml:String;
	final message:String;
	final lineNumber:Int;
	final position:Int;
	final positionAtLine:Int;
}

private function parseError(vm:VM, e:haxe.xml.Parser.XmlParserException):Value {
	var position = 0;
	var column = 0;
	for (c in new haxe.iterators.StringIteratorUnicode(e.xml.substr(0, e.position))) {
		vm.spend(1);
		position++;
		if (c == 10)
			column = 0;
		else if (c != 13)
			column++;
	}
	return VXmlError({
		xml: e.xml,
		message: e.message,
		lineNumber: e.lineNumber,
		position: position,
		positionAtLine: column
	});
}

function description(e:ParseError):String
	return 'haxe.xml.XmlParserException: ${e.message} at line ${e.lineNumber} char ${e.positionAtLine}';

function errorField(e:ParseError, name:String):Value
	return switch name {
		case "xml": VString(e.xml);
		case "message": VString(e.message);
		case "lineNumber": VInt(e.lineNumber);
		case "position": VInt(e.position);
		case "positionAtLine": VInt(e.positionAtLine);
		case "toString": VBuiltin(name, _ -> VString(description(e)));
		default: VNull;
	}

/** Keep the interpreter's numeric order independent of host enum storage. */
private function kindNames():Array<String>
	return [
		Xml.Element.toString(),
		Xml.PCData.toString(),
		Xml.CData.toString(),
		Xml.Comment.toString(),
		Xml.DocType.toString(),
		Xml.ProcessingInstruction.toString(),
		Xml.Document.toString()
	];

private function node(x:Xml):Value
	return x == null ? VNull : VXml(x);

function lookup(owner:String, name:String):Value {
	final key = owner + "." + name;
	function invalid():Value
		throw new Unsupported('Invalid XML operation $key');
	function create(factory:String->Xml):Value {
		return VNative(key, (vm, args) -> switch args {
			case [VString(s)]:
				vm.spend(s.length);
				VXml(factory(s));
			default: invalid();
		});
	}
	return switch [owner, name] {
		case ["Xml", "parse"] | ["haxe.xml.Parser", "parse"]:
			VNative(key, (vm, args) -> switch args {
				case [VString(s)] | [VString(s), _] if (owner == "haxe.xml.Parser" || args.length == 1):
					vm.spend(s.length);
					final strict = args.length == 2 && args[1].match(VBool(true));
					try VXml(haxe.xml.Parser.parse(s, strict)) catch (e:haxe.xml.Parser.XmlParserException) throw ThrowSignal(parseError(vm, e));
				default: invalid();
			});
		case ["haxe.xml.Printer", "print"]:
			VNative(key, (vm, args) -> switch args {
				case [VXml(x)] | [VXml(x), _]: VString(print(vm, x, args.length == 2 && args[1].match(VBool(true))));
				default: invalid();
			});
		case ["Xml", "createDocument"]: VBuiltin(key, args -> args.length == 0 ? VXml(Xml.createDocument()) : invalid());
		case ["Xml", "createElement"]: create(Xml.createElement);
		case ["Xml", "createPCData"]: create(Xml.createPCData);
		case ["Xml", "createCData"]: create(Xml.createCData);
		case ["Xml", "createComment"]: create(Xml.createComment);
		case ["Xml", "createDocType"]: create(Xml.createDocType);
		case ["Xml", "createProcessingInstruction"]: create(Xml.createProcessingInstruction);
		case ["_Xml.XmlType_Impl_", "toString"]:
			final names = kindNames();
			VBuiltin(key, args -> switch args {
				case [VInt(i)] if (i >= 0 && i < names.length): VString(names[i]);
				default: invalid();
			});
		case ["Xml" | "_Xml.XmlType_Impl_", _]:
			for (i => kind in kindNames())
				if (name == kind)
					return VInt(i);
			invalid();
		default: invalid();
	}
}

private function attributes(x:Xml, vm:Null<VM>):Array<String> {
	final names = [
		for (k in x.attributes()) {
			vm?.spend(1);
			k;
		}
	];
	MacroInterpSerializer.sortStrings(vm, names);
	return names;
}

/** Host Xml implementations differ in both checks and diagnostics.
	Validate at the point of access, including inlined reads of children. */
private function validate(x:Xml, name:String) {
	final kind = x.nodeType;
	switch name {
		case "nodeName" | "get" | "set" | "remove" | "exists" | "attributes":
			if (kind != Xml.Element)
				throw ThrowSignal(VString('Bad node type, expected Element but found ${kind.toString()}'));
		case "nodeValue":
			if (kind == Xml.Element || kind == Xml.Document)
				throw ThrowSignal(VString('Bad node type, unexpected ${kind.toString()}'));
		case "children" | "firstChild" | "firstElement" | "elements" | "elementsNamed" | "iterator" | "addChild" | "insertChild" | "removeChild":
			if (kind != Xml.Element && kind != Xml.Document)
				throw ThrowSignal(VString('Bad node type, expected Element or Document but found ${kind.toString()}'));
		default:
	}
}

function field(vm:VM, x:Xml, name:String):Value {
	if (name == "nodeName" || name == "nodeValue" || name == "children")
		validate(x, name);
	try
		return switch name {
			case "nodeType": VInt(kindNames().indexOf(x.nodeType.toString()));
			case "nodeName": VString(x.nodeName);
			case "nodeValue": VString(x.nodeValue);
			case "parent": node(x.parent);
			// The eval typer inlines firstChild and iterator through this array.
			case "children": arrayValue([
					for (c in x) {
						vm.spend(1);
						VXml(c);
					}
				]);
			default: VNative(name, (runtime, args) -> method(runtime, x, name, args));
		} catch (s:String)
		throw ThrowSignal(VString(s));
}

function write(x:Xml, name:String, v:Value):Value {
	validate(x, name);
	try
		return switch v {
			case VString(s) if (name == "nodeName"):
				x.nodeName = s;
				v;
			case VString(s) if (name == "nodeValue"):
				x.nodeValue = s;
				v;
			default: throw new Unsupported('Invalid Xml.$name assignment');
		} catch (s:String)
		throw ThrowSignal(VString(s));
}

private function method(vm:VM, x:Xml, name:String, args:Array<Value>):Value {
	validate(x, name);
	try
		return switch args {
			case [] if (name == "get_nodeName" || name == "get_nodeValue"): field(vm, x, name.substr(4));
			case [v] if (name == "set_nodeName" || name == "set_nodeValue"): write(x, name.substr(4), v);
			case [VString(k)] if (name == "get"):
				final s = x.get(k);
				s == null ? VNull : VString(s);
			case [VString(k), VString(s)] if (name == "set"):
				x.set(k, s);
				VNull;
			case [VString(k)] if (name == "exists"): VBool(x.exists(k));
			case [VString(k)] if (name == "remove"):
				x.remove(k);
				VNull;
			case [] if (name == "attributes"):
				final it = attributes(x, vm).iterator();
				cursor(() -> it.hasNext(), () -> VString(it.next()));
			case [] if (name == "iterator"):
				final it = x.iterator();
				cursor(() -> it.hasNext(), () -> node(it.next()));
			case [] | [VString(_)] if ((name == "elements" && args.length == 0) || (name == "elementsNamed" && args.length == 1)):
				final items = [];
				for (child in x) {
					vm.spend(1);
					if (child.nodeType == Xml.Element && (name == "elements" || MacroInterpOps.equal(args[0], VString(child.nodeName))))
						items.push(child);
				}
				final it = items.iterator();
				cursor(() -> it.hasNext(), () -> node(it.next()));
			case [] if (name == "firstChild"): node(x.firstChild());
			case [] if (name == "firstElement"):
				for (c in x) {
					vm.spend(1);
					if (c.nodeType == Xml.Element)
						return VXml(c);
				}
				VNull;
			case [VXml(c)] | [VXml(c), VInt(_)] if ((name == "addChild" && args.length == 1)
				|| (name == "insertChild" && args.length == 2)):
				if (c.parent != null)
					for (_ in c.parent)
						vm.spend(1);
				if (name == "addChild")
					x.addChild(c);
				else {
					for (_ in x)
						vm.spend(1);
					x.insertChild(c, MacroInterpOps.integer(args[1]));
				}
				VNull;
			case [VXml(c)] if (name == "removeChild"):
				for (_ in x)
					vm.spend(1);
				VBool(x.removeChild(c));
			case [] if (name == "toString"): VString(print(vm, x, false));
			default: throw new Unsupported('Invalid Xml.$name call');
		} catch (s:String)
		throw ThrowSignal(VString(s));
}

/** An instruction or doctype alone does not open a closing tag. Once a
	printable child exists the entire child sequence is emitted. */
private function hasChildren(x:Xml, vm:Null<VM>):Bool {
	for (child in x) {
		vm?.spend(1);
		switch child.nodeType {
			case Element | PCData:
				return true;
			case CData | Comment:
				final text = child.nodeValue;
				vm?.spend(text.length);
				if (StringTools.ltrim(text).length != 0)
					return true;
			default:
		}
	}
	return false;
}

/** Attribute iteration is descending on eval. Let the linked printer escape
	leaf text while controlling order and indentation at the element boundary. */
function print(vm:Null<VM>, root:Xml, pretty:Bool):String {
	final out = new StringBuf();
	final active = new ObjectMap<Xml, Bool>();
	final newline = pretty ? "\n" : "";
	function visit(x:Xml, indent:String, depth:Int) {
		vm?.spend(1 + indent.length);
		if (depth > 128 || active.exists(x))
			throw new Unsupported("Cyclic or deeply nested XML");
		active.set(x, true);
		if (x.nodeType == Xml.Document) {
			for (c in x)
				visit(c, indent, depth + 1);
		} else if (x.nodeType == Xml.Element) {
			vm?.spend(x.nodeName.length);
			out.add(indent + "<" + x.nodeName);
			for (k in attributes(x, vm)) {
				final s = x.get(k);
				vm?.spend(k.length + s.length);
				out.add(' ' + k + '="' + StringTools.htmlEscape(s, true) + '"');
			}
			if (!hasChildren(x, vm))
				out.add("/>" + newline);
			else {
				out.add(">" + newline);
				for (c in x)
					visit(c, pretty ? indent + "\t" : indent, depth + 1);
				out.add(indent + "</" + x.nodeName + ">" + newline);
			}
		} else {
			vm?.spend(x.nodeValue.length);
			final text = haxe.xml.Printer.print(x, false);
			if (text != "")
				out.add((x.nodeType == Xml.ProcessingInstruction || x.nodeType == Xml.DocType ? "" : indent) + text + newline);
		}
		active.remove(x);
	}
	visit(root, "", 0);
	return out.toString();
}

/** Traverse parents as well as children so a snapshot rooted at a leaf
	preserves its siblings. Allocate each node before linking either direction. */
function copy(root:Xml, seen:ObjectMap<Xml, Xml>, ?vm:VM):Xml {
	final queue = [];
	function allocate(x:Xml):Xml {
		if (seen.exists(x))
			return seen.get(x);
		vm?.spend(1);
		final result = switch x.nodeType {
			case Element:
				final e = Xml.createElement(x.nodeName);
				for (k in x.attributes()) {
					vm?.spend(1);
					e.set(k, x.get(k));
				}
				e;
			case Document: Xml.createDocument();
			case PCData: Xml.createPCData(x.nodeValue);
			case CData: Xml.createCData(x.nodeValue);
			case Comment: Xml.createComment(x.nodeValue);
			case DocType: Xml.createDocType(x.nodeValue);
			case ProcessingInstruction: Xml.createProcessingInstruction(x.nodeValue);
		}
		seen.set(x, result);
		queue.push(x);
		return result;
	}
	final result = allocate(root);
	while (queue.length > 0) {
		final x = queue.pop();
		if (x.parent != null)
			allocate(x.parent);
		if (x.nodeType == Xml.Document || x.nodeType == Xml.Element)
			for (c in x) {
				vm?.spend(1);
				seen.get(x).addChild(allocate(c));
			}
	}
	return result;
}
