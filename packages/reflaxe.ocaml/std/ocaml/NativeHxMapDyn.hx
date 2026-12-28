package ocaml;

/**
	Checked erased-input readers for the OCaml target's mutable-map primitive.

	Reflection has no static key or value type. Separating these erased readers
	from `haxe.ds.NativeHxMap` keeps the typed Map storage extern free of
	`Dynamic` and avoids adding reflection-only signatures to programs that do
	not inspect maps dynamically.
**/
@:noCompletion
@:ocamlRuntime("haxe-map")
@:native("HxMap")
extern class NativeHxMapDyn {
	static function is_string_map(value:Dynamic):Bool;
	static function is_int_map(value:Dynamic):Bool;
	static function is_object_map(value:Dynamic):Bool;

	static function keys_string_dyn(value:Dynamic):std.Array<String>;
	static function keys_int_dyn(value:Dynamic):std.Array<Int>;
	static function keys_object_dyn(value:Dynamic):std.Array<Dynamic>;

	static function get_string_dyn(value:Dynamic, key:String):Dynamic;
	static function get_int_dyn(value:Dynamic, key:Int):Dynamic;
	static function get_object_dyn(value:Dynamic, key:Dynamic):Dynamic;
}
