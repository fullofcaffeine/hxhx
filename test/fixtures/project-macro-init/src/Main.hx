class Main {
	static function main():Void {
		final flag = #if HXHX_INIT_FLAG "defined:alpha_7" #else "missing" #end;
		Sys.println("init=" + flag + ":" + InitGenerated.describe());
	}
}
