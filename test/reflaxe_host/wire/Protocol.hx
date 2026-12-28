package wire;

/**
	One request per line in either direction. Escape only line delimiters and
	the escape marker. Lengths inside the frame still count Haxe characters.
**/
inline final BEGIN = "reflaxe-wire.v1/program";

inline final MODULE = "reflaxe-wire.v1/module";
inline final RESOLVE = "reflaxe-wire.v1/resolve";
inline final DONE = "reflaxe-wire.v1/done";

function send(payload:String):Void {
	final line = StringTools.replace(StringTools.replace(StringTools.replace(payload, "%", "%25"), "\r", "%0D"), "\n", "%0A");
	final out = Sys.stdout();
	out.writeString(line + "\n");
	out.flush();
}

function receive():String {
	final line = Sys.stdin().readLine();
	return StringTools.replace(StringTools.replace(StringTools.replace(line, "%0A", "\n"), "%0D", "\r"), "%25", "%");
}
