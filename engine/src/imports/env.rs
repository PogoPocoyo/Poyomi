// Adapted from the MIT-licensed aidoku-rs test runner. See vendor/source.json.
use crate::{Ptr, WasmEnv};
use crate::FunctionEnvMut;

pub fn abort(mut env: FunctionEnvMut<WasmEnv>) {
	env.data_mut().write_stdout("error: abort called.\n");
}

pub fn print(mut env: FunctionEnvMut<WasmEnv>, ptr: Ptr, len: u32) {
	let Ok(str) = env.data().read_string(&env, ptr, len) else {
		env.data_mut()
			.write_stdout("error: failed to read string for printing.\n");
		return;
	};
	env.data_mut().write_stdout(&str);
	env.data_mut().write_stdout("\n");
}

pub fn sleep(_env: FunctionEnvMut<WasmEnv>, seconds: i32) {
	std::thread::sleep(std::time::Duration::from_secs(seconds.clamp(0,1) as u64));
}

pub fn send_partial_result(mut env:FunctionEnvMut<WasmEnv>,value:i32){if value<=0{return}if let Ok(bytes)=env.data().read_item_bytes(&env,value as u32){if env.data().collecting_home{if let Ok(partial)=postcard::from_bytes::<aidoku::HomePartialResult>(&bytes){crate::runtime::apply_home_partial(&mut env.data_mut().home_partial,partial);}return}if let Ok(manga)=postcard::from_bytes::<aidoku::Manga>(&bytes){env.data_mut().partial=Some(manga);}}}
