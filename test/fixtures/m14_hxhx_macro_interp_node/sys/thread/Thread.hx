package sys.thread;

/** The unrelated subprocess client references Thread.create on non-eval
	targets. Node has no implementation. Full DCE drops the entire client
	from the bridge test, so any accidental use fails at runtime. */
extern class Thread {
	public static function create(work:() -> Void):Thread;
}
