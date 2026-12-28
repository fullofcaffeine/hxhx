abstract Score(Int) from Int to Int {}
abstract GenericBox<T>(T) from T to T {}

enum abstract Flag(Int) to Int {
	var Zero = 0;
	var One = 1;
}

class Main {
	static function main() {
		final positions = ["second" => 1];
		final counters = [4, 8];
		var index:Null<Int> = null;
		if (positions.exists("second"))
			index = positions.get("second");
		if (index == null || counters[index]++ != 8 || counters[1] != 9 || --counters[index] != 8 || counters[0] != 4)
			throw "array update lost the nullable index";
		final ints:Array<Int> = [10, 20];
		final floats:Array<Float> = [1.5, 2.5];
		final bools:Array<Bool> = [true, false];
		final nInts:Array<Null<Int>> = [7];
		final nFloats:Array<Null<Float>> = [3.5];
		final nBools:Array<Null<Bool>> = [true];
		final strs:Array<String> = ["ok"];
		final boxes:Array<GenericBox<Int>> = [55];
		final boxIn:GenericBox<Int> = boxes[0];
		final boxOob:Dynamic = boxes[5];
		final dynArr:Array<Dynamic> = [1];

		// Lines 1-2: in-bounds and nullable/generic-abstract OOB reads (checked directly against `haxe --interp`).
		Sys.println("inbounds " + ints[0] + " " + floats[0] + " " + bools[0] + " " + nInts[0] + " " + nFloats[0] + " " + nBools[0] + " " + strs[0] + " "
			+ boxIn);
		Sys.println("nullable_oob " + (nInts[5] == null) + " " + (nFloats[5] == null) + " " + (nBools[5] == null) + " " + (strs[5] == null) + " "
			+ (dynArr[5] == null) + " " + (boxOob == null));

		// Out-of-bounds positive and negative reads on non-empty typed primitive arrays.
		Sys.println("oob_pos " + ints[5] + " " + floats[5] + " " + bools[5]);
		Sys.println("oob_neg " + ints[-1] + " " + floats[-1] + " " + bools[-1]);

		// Out-of-bounds reads on empty typed primitive arrays (ObjStore [||]).
		final emptyInts:Array<Int> = [];
		final emptyFloats:Array<Float> = [];
		final emptyBools:Array<Bool> = [];
		Sys.println("empty " + emptyInts[0] + " " + emptyFloats[0] + " " + emptyBools[0]);

		// Sparse writes and grow-resize fill holes with hx_null in ObjStore; typed reads must default them.
		final sparseInts:Array<Int> = [];
		sparseInts[2] = 42;
		final sparseFloats:Array<Float> = [];
		sparseFloats[2] = 2.5;
		final sparseBools:Array<Bool> = [];
		sparseBools[2] = true;
		Sys.println("sparse_int " + sparseInts[0] + " " + sparseInts[1] + " " + sparseInts[2] + " " + sparseInts[3]);
		Sys.println("sparse_float " + sparseFloats[0] + " " + sparseFloats[2] + " " + sparseFloats[3]);
		Sys.println("sparse_bool " + sparseBools[0] + " " + sparseBools[2] + " " + sparseBools[3]);

		final resizedInts:Array<Int> = [9];
		resizedInts.resize(3);
		Sys.println("resize_int " + resizedInts[0] + " " + resizedInts[1] + " " + resizedInts[2]);

		// Arithmetic and boolean control flow on out-of-bounds primitive reads.
		final idx:Null<Int> = 4;
		final nullIdxRead:Int = idx != null ? ints[idx] : -1;
		Sys.println("ops "
			+ (ints[5] + 1)
			+ " "
			+ (floats[5] * 2.0)
			+ " "
			+ (bools[5] ? "yes" : "no")
			+ " "
			+ (!bools[5])
			+ " "
			+ nullIdxRead);

		// Int32 and value/enum abstracts over Int also default to 0.
		final i32s:Array<haxe.Int32> = [3];
		final scores:Array<Score> = [11];
		final flags:Array<Flag> = [One];
		Sys.println("abstracts " + i32s[0] + "/" + i32s[4] + " " + scores[0] + "/" + scores[4] + " " + flags[0] + "/" + flags[4]);
	}
}
