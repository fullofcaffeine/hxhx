import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	End-to-end Stage3 OCaml integration test for bundled `sys.thread.*` providers,
	`NextEventTime` Float/`Null<Float>` enum payloads, `NativeHxThread` static extern ABI,
	and `haxe.Timer` under `target.threaded=1`.

	Why
	- Seams 2, 3, and 4 each unlock one piece of threaded standard-library support on native
	  OCaml: bundled `ocaml/_std/sys/thread/*` sources, `Float`/`Null<Float>` enum payloads
	  (`EventLoop.NextEventTime`), and `Dynamic`/`()->Void`/`Null<Float>->Float` static
	  `@:native` extern calls (`NativeHxThread`).
	- Compiling and executing a real Haxe program through `Stage3Compiler.runRequest` proves
	  all three seams work together under production classpath resolution, defines
	  (`target.threaded=1`), OCaml codegen, native `ocamlopt` linking, and runtime execution,
	  with deterministic stdout matching upstream Haxe 4.3.7 `--interp`.
**/
class M14Stage3SysThreadRuntimeTest {
	static function main():Void {
		final root = haxe.io.Path.normalize(".tmp/m14_stage3_sys_thread_runtime_" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(root);
		try {
			final srcDir = root + "/src";
			FileSystem.createDirectory(srcDir);
			File.saveContent(srcDir + "/Main.hx", runtimeProgramSource());

			final expected = runUpstream(srcDir);
			final compiled = compileWithStage3(root, srcDir);
			require(compiled.code == 0, "Stage3 OCaml compilation of sys.thread runtime program failed:\n" + compiled.output);

			// Confirm the extern host module was not emitted as a placeholder OCaml unit.
			require(!FileSystem.exists(root + "/out/Sys_thread_NativeHxThread.ml"),
				"NativeHxThread must bind directly to HxThread without emitting a placeholder module");

			final actual = runBinary(root + "/out/out.exe");
			require(actual == expected,
				"native sys.thread runtime output differs from upstream Haxe 4.3.7:\n--- actual ---\n"
				+ actual
				+ "\n--- expected ---\n"
				+ expected);
		} catch (error:haxe.Exception) {
			deleteRecursive(root);
			throw error;
		}
		deleteRecursive(root);
		Sys.println("M14_STAGE3_SYS_THREAD_RUNTIME:PASS");
	}

	static function runtimeProgramSource():String {
		return [
			"import haxe.Timer;",
			"import sys.thread.Condition;",
			"import sys.thread.Deque;",
			"import sys.thread.ElasticThreadPool;",
			"import sys.thread.EventLoop;",
			"import sys.thread.FixedThreadPool;",
			"import sys.thread.IThreadPool;",
			"import sys.thread.Lock;",
			"import sys.thread.Mutex;",
			"import sys.thread.NoEventLoopException;",
			"import sys.thread.Semaphore;",
			"import sys.thread.Thread;",
			"import sys.thread.ThreadPoolException;",
			"import sys.thread.Tls;",
			"",
			"class Main {",
			"\tstatic function describeNext(next:NextEventTime):String {",
			"\t\treturn switch next {",
			"\t\t\tcase Now: \"now\";",
			"\t\t\tcase Never: \"never\";",
			"\t\t\tcase AnyTime(null): \"any:null\";",
			"\t\t\tcase AnyTime(t): \"any:\" + (t + 0.5);",
			"\t\t\tcase At(t): \"at:\" + (t + 0.25);",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function hasWaitTarget(next:NextEventTime):Bool {",
			"\t\treturn switch next {",
			"\t\t\tcase AnyTime(_) | At(_): true;",
			"\t\t\tcase _: false;",
			"\t\t};",
			"\t}",
			"",
			"\tstatic function checkNextEventTime():Void {",
			"\t\tvar nextAt:Null<Float> = 3.5;",
			"\t\tfinal samples = [",
			"\t\t\tNextEventTime.Now,",
			"\t\t\tNextEventTime.Never,",
			"\t\t\tNextEventTime.AnyTime(null),",
			"\t\t\tNextEventTime.AnyTime(0),",
			"\t\t\tNextEventTime.AnyTime(1.25),",
			"\t\t\tNextEventTime.At(0),",
			"\t\t\tNextEventTime.At(2.5),",
			"\t\t\tNextEventTime.At(nextAt)",
			"\t\t];",
			"\t\tfor (sample in samples) {",
			"\t\t\tSys.println(\"next=\" + describeNext(sample) + \"|\" + hasWaitTarget(sample) + \"|\" + Std.string(sample));",
			"\t\t}",
			"\t\tSys.println(\"nextEq=\" + Type.enumEq(NextEventTime.At(0), NextEventTime.At(0.0))",
			"\t\t\t+ \":\" + Type.enumEq(NextEventTime.AnyTime(null), NextEventTime.AnyTime(null))",
			"\t\t\t+ \":\" + Type.enumEq(NextEventTime.AnyTime(null), NextEventTime.AnyTime(0))",
			"\t\t\t+ \":\" + Type.enumEq(NextEventTime.At(nextAt), NextEventTime.At(3.5)));",
			"\t}",
			"",
			"\tstatic function checkSyncPrimitives():Void {",
			"\t\tfinal lock = new Lock();",
			"\t\tSys.println(\"lock_timeout_empty=\" + lock.wait(0.01));",
			"\t\tlock.release();",
			"\t\tSys.println(\"lock_timeout_ready=\" + lock.wait(1.0));",
			"\t\tlock.release();",
			"\t\tSys.println(\"lock_wait_ready=\" + lock.wait());",
			"",
			"\t\tfinal mutex = new Mutex();",
			"\t\tmutex.acquire();",
			"\t\tmutex.release();",
			"\t\tfinal tried = mutex.tryAcquire();",
			"\t\tSys.println(\"mutex_try=\" + tried);",
			"\t\tif (tried)",
			"\t\t\tmutex.release();",
			"",
			"\t\tfinal sem = new Semaphore(0);",
			"\t\tSys.println(\"sem_timeout_empty=\" + sem.tryAcquire(0.01));",
			"\t\tsem.release();",
			"\t\tSys.println(\"sem_timeout_ready=\" + sem.tryAcquire(1.0));",
			"\t\tSys.println(\"sem_try_empty=\" + sem.tryAcquire());",
			"\t\tsem.release();",
			"\t\tsem.acquire();",
			"\t\tSys.println(\"sem_acquire=ok\");",
			"\t}",
			"",
			"\tstatic function checkDequeAndTls():Void {",
			"\t\tfinal deque = new Deque<Int>();",
			"\t\tSys.println(\"deque_empty=\" + (deque.pop(false) == null));",
			"\t\tdeque.add(10);",
			"\t\tdeque.add(20);",
			"\t\tdeque.push(5);",
			"\t\tSys.println(\"deque_items=\" + deque.pop(false) + \",\" + deque.pop(false) + \",\" + deque.pop(false) + \",\" + (deque.pop(false) == null));",
			"",
			"\t\tfinal tls = new Tls<String>();",
			"\t\tSys.println(\"tls_init=\" + (tls.value == null));",
			"\t\ttls.value = \"main-value\";",
			"\t\tSys.println(\"tls_set=\" + tls.value);",
			"\t\tfinal workerDone = new Lock();",
			"\t\tfinal workerObserved = new Deque<String>();",
			"\t\tThread.create(() -> {",
			"\t\t\tfinal before = tls.value;",
			"\t\t\ttls.value = \"worker-value\";",
			"\t\t\tfinal after = tls.value;",
			"\t\t\tworkerObserved.add((before == null ? \"null\" : before) + \"->\" + after);",
			"\t\t\tworkerDone.release();",
			"\t\t});",
			"\t\tworkerDone.wait();",
			"\t\tSys.println(\"tls_worker=\" + workerObserved.pop(false));",
			"\t\tSys.println(\"tls_main_after=\" + tls.value);",
			"\t\ttls.value = null;",
			"\t\tSys.println(\"tls_cleared=\" + (tls.value == null));",
			"\t}",
			"",
			"\tstatic function checkThreadsEventLoopAndTimer():Void {",
			"\t\tfinal mainThread = Thread.current();",
			"\t\tfinal worker = Thread.create(() -> {",
			"\t\t\tvar caughtNoLoop = false;",
			"\t\t\ttry {",
			"\t\t\t\tfinal _ = Thread.current().events;",
			"\t\t\t} catch (e:NoEventLoopException) {",
			"\t\t\t\tcaughtNoLoop = true;",
			"\t\t\t}",
			"\t\t\tfinal incoming:String = cast Thread.readMessage(true);",
			"\t\t\tmainThread.sendMessage(incoming + \":noLoop=\" + caughtNoLoop);",
			"\t\t});",
			"\t\tworker.sendMessage(\"ping\");",
			"\t\tfinal reply:String = cast Thread.readMessage(true);",
			"\t\tSys.println(\"thread_msg=\" + reply);",
			"",
			"\t\t// Run the EventLoop + Timer lifecycle on a fresh worker thread so both",
			"\t\t// upstream Haxe 4.3.7 --interp and native OCaml execute the exact same",
			"\t\t// Thread.runWithEventLoop path.",
			"\t\tfinal loopDone = new Lock();",
			"\t\tfinal loopResults = new Deque<String>();",
			"\t\tThread.create(() -> {",
			"\t\t\tvar ranOneTime = false;",
			"\t\t\tvar ranPromised = false;",
			"\t\t\tvar repeatCount = 0;",
			"\t\t\tThread.runWithEventLoop(() -> {",
			"\t\t\t\tfinal events = Thread.current().events;",
			"\t\t\t\tevents.run(() -> {",
			"\t\t\t\t\tranOneTime = true;",
			"\t\t\t\t});",
			"\t\t\t\tevents.promise();",
			"\t\t\t\tThread.create(() -> {",
			"\t\t\t\t\tevents.runPromised(() -> {",
			"\t\t\t\t\t\tranPromised = true;",
			"\t\t\t\t\t});",
			"\t\t\t\t});",
			"\t\t\t\tvar handle:EventHandler = null;",
			"\t\t\t\thandle = events.repeat(() -> {",
			"\t\t\t\t\trepeatCount++;",
			"\t\t\t\t\tif (repeatCount >= 2)",
			"\t\t\t\t\t\tevents.cancel(handle);",
			"\t\t\t\t}, 5);",
			"\t\t\t\tfinal timer = new Timer(100);",
			"\t\t\t\ttimer.stop();",
			"\t\t\t});",
			"\t\t\tloopResults.add(\"loop=\" + ranOneTime + \":\" + ranPromised + \":\" + repeatCount);",
			"\t\t\tloopDone.release();",
			"\t\t});",
			"\t\tloopDone.wait();",
			"\t\tSys.println(loopResults.pop(false));",
			"\t\tSys.println(\"timer_stamp=\" + (Timer.stamp() >= 0));",
			"\t}",
			"",
			"\tstatic function runOnPool(pool:IThreadPool, task:() -> Void):Void {",
			"\t\tpool.run(task);",
			"\t}",
			"",
			"\tstatic function checkConditionAndThreadPools():Void {",
			"\t\tfinal cond = new Condition();",
			"\t\tvar ready = false;",
			"\t\tcond.acquire();",
			"\t\tThread.create(() -> {",
			"\t\t\tcond.acquire();",
			"\t\t\tready = true;",
			"\t\t\tcond.signal();",
			"\t\t\tcond.release();",
			"\t\t});",
			"\t\twhile (!ready)",
			"\t\t\tcond.wait();",
			"\t\tcond.release();",
			"\t\tSys.println(\"cond_signal=\" + ready);",
			"",
			"\t\tfinal fixedDone = new Lock();",
			"\t\tfinal fixed = new FixedThreadPool(1);",
			"\t\tvar fixedRan = false;",
			"\t\trunOnPool(fixed, () -> {",
			"\t\t\tfixedRan = true;",
			"\t\t\tfixedDone.release();",
			"\t\t});",
			"\t\tfixedDone.wait();",
			"\t\tfixed.shutdown();",
			"\t\tvar rejectedAfterShutdown = false;",
			"\t\ttry {",
			"\t\t\tfixed.run(() -> {});",
			"\t\t} catch (e:ThreadPoolException) {",
			"\t\t\trejectedAfterShutdown = true;",
			"\t\t}",
			"\t\tSys.println(\"fixed_pool=\" + fixedRan + \":\" + fixed.isShutdown + \":\" + rejectedAfterShutdown);",
			"",
			"\t\tvar rejectedZero = false;",
			"\t\ttry {",
			"\t\t\tnew ElasticThreadPool(0);",
			"\t\t} catch (e:ThreadPoolException) {",
			"\t\t\trejectedZero = true;",
			"\t\t}",
			"\t\tfinal elasticDone = new Lock();",
			"\t\tfinal elastic = new ElasticThreadPool(1);",
			"\t\tvar elasticRan = false;",
			"\t\telastic.run(() -> {",
			"\t\t\telasticRan = true;",
			"\t\t\telasticDone.release();",
			"\t\t});",
			"\t\telasticDone.wait();",
			"\t\telastic.shutdown();",
			"\t\tSys.println(\"elastic_pool=\" + rejectedZero + \":\" + elasticRan + \":\" + elastic.isShutdown);",
			"\t}",
			"",
			"\tstatic function main():Void {",
			"\t\tcheckNextEventTime();",
			"\t\tcheckSyncPrimitives();",
			"\t\tcheckDequeAndTls();",
			"\t\tcheckThreadsEventLoopAndTimer();",
			"\t\tcheckConditionAndThreadPools();",
			"\t}",
			"}"
		].join("\n") + "\n";
	}

	static function compileWithStage3(outRoot:String, sourceDir:String):{code:Int, output:String} {
		final context = new CompilationRequestContext(0, true, false);
		final code = Stage3Compiler.runRequest([
			"--hxhx-no-run",
			"--hxhx-out",
			outRoot + "/out",
			"-cp",
			sourceDir,
			"-main",
			"Main"
		], context);
		final text = context.output.events().map(event -> event.text).join("");
		context.close(code == 0);
		return {code: code, output: text};
	}

	static function haxeBin():String {
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function runUpstream(sourceDir:String):String {
		final timeout = Sys.systemName() == "Mac" ? "gtimeout" : "timeout";
		final process = new sys.io.Process(timeout, ["60", haxeBin(), "-cp", sourceDir, "--run", "Main"]);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, "upstream haxe --run Main failed in " + sourceDir + " (" + code + "): " + errors);
		return output;
	}

	static function runBinary(command:String):String {
		final timeout = Sys.systemName() == "Mac" ? "gtimeout" : "timeout";
		final process = new sys.io.Process(timeout, ["60", command]);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		require(code == 0, command + " exited " + code + ": " + errors);
		return output;
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}
}
