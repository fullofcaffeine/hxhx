import haxe.io.Bytes;
import reflaxe.ocaml.util.OcamlSha256;
#if (!macro && eval)
import reflaxe.ocaml.lowered.OcamlLocalConversionIdentity.occurrenceId;
import reflaxe.ocaml.lowered.OcamlLocalConversionModel.OcamlLocalConversionRole;
import reflaxe.ocaml.tooling.ReflaxeOcamlInspection;
#end

/** Fixed FIPS 180-4 UTF-8 SHA-256 vectors verified across macro and standalone hosts. */
class HostDigest {
	static function check(value:String, expected:String):Void {
		if (OcamlSha256.encode(value) != expected || OcamlSha256.bytes(Bytes.ofString(value)) != expected)
			throw "Host digest mismatch for " + value;
	}

	static function checkAll():Void {
		check("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
		check("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
		check("é", "4a99557e4033c3539de2eb65472017cad5f9557f7a0625a09f1c3f6e2ba69c4c");
		check("日本語", "77710aedc74ecfa33685e33a6c7df5cc83004da1bdcef7fb280f5c2b2e97e0a5");
		check("é🚀", "5db4d7b036b83313f6bf71b894e20df431c6641a66b76a9a34f09025568468d2");
		check(StringTools.lpad("", "a", 55), "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318");
		check(StringTools.lpad("", "a", 56), "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a");
		check(StringTools.lpad("", "a", 64), "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb");
		if (OcamlSha256.bytes(Bytes.ofHex("00ff8001")) != "6509423fd9da5c225d2f8619ffae394b40f9f7686fee55a38c54b1424ac65f46")
			throw "Host binary digest mismatch";
	}

	#if macro
	public static function verifyMacro():Void {
		checkAll();
		trace("MACRO_DIGEST_OK");
	}
	#end

	#if !macro
	static function main():Void {
		#if (!reflaxe_host || !reflaxe_runtime)
		#error "Expected a standalone Reflaxe host"
		#end
		checkAll();
		#if eval
		final expectedId = occurrenceId({
			functionId: "Main::run",
			programRevision: "sha256:prog",
			bodyRevision: "sha256:body",
			pipelineRevision: "v1"
		}, "v1", OcamlLocalConversionRole.Read, {
			file: "café/src/Main.hx",
			min: 1,
			max: 12
		});
		final inspectedId = @:privateAccess ReflaxeOcamlInspection.localConversionOccurrenceId({
			id: expectedId,
			localId: "v1",
			role: "read",
			sourceFile: "café/src/Main.hx",
			sourceMin: 1,
			sourceMax: 12,
			inputSemanticTypeId: "Int",
			inputCarrierTypeId: "int",
			outputSemanticTypeId: "Null<Int>",
			outputCarrierTypeId: "int option",
			conversion: "box",
			reason: "test",
			proofId: "proof",
			proofClaim: "claim",
			profileEligibility: ["portable"],
			functionId: "Main::run",
			programRevision: "sha256:prog",
			bodyRevision: "sha256:body",
			pipelineRevision: "v1",
			unsafeOperationId: null
		});
		if (expectedId != inspectedId)
			throw 'Non-ASCII inspection occurrence mismatch: $expectedId != $inspectedId';
		#end
		trace("HOST_DIGEST_OK");
	}
	#end
}
