/** The Node probe only needs the process working directory. */
@:native("process")
extern class Sys {
	@:native("cwd") static function getCwd():String;
}
