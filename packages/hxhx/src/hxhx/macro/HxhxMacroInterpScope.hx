package hxhx.macro;

import hxhx.Stage3BuildMacroPreparationError;
import hxhxmacrointerp.MacroInterpControl;

/** Haxe wraps non-exception values in its catch-all. Preserve the compiler's
	structured failures and the VM's control signals across cleanup. */
function protect<T>(body:() -> T, finish:Bool->Void):T {
	final result = try body() catch (e:MacroInterpControl) {
		finish(false);
		throw e;
	} catch (e:TyperError) {
		finish(false);
		throw e;
	} catch (e:Stage3BuildMacroPreparationError) {
		finish(false);
		throw e;
	} catch (e:String) {
		finish(false);
		throw e;
	} catch (e:haxe.Exception) {
		finish(false);
		throw e;
	}
	finish(true);
	return result;
}

/** forCall begins a new validity epoch. Save the parent before constructing services. */
function scoped<T>(body:() -> T):T {
	final saved = MacroTypeHandles.enterCallScope();
	return protect(body, _ -> MacroTypeHandles.exitCallScope(saved));
}

/** The argument binder already labels its errors. Preserve those messages
	and the compiler's positioned errors, including across nested calls. */
function atCall<T>(prefix:String, body:() -> T):T {
	try
		return body()
	catch (signal:MacroInterpControl)
		throw signal
	catch (error:TyperError)
		throw error
	catch (error:Stage3BuildMacroPreparationError)
		throw error
	catch (message:String)
		throw StringTools.startsWith(message, prefix) ? message : prefix + message
	catch (error:haxe.Exception)
		throw prefix + error.message;
}
