pub mod libs;pub mod imports;
pub use libs::{WasmEnv,Rid,Ptr,FFIResult};pub type FunctionEnvMut<'a,T>=wasmi::Caller<'a,T>;
pub fn write_memory(env:&mut FunctionEnvMut<WasmEnv>,ptr:u32,data:&[u8])->anyhow::Result<()>{let mem=env.data().memory.ok_or(anyhow::anyhow!("Memory not initialized"))?;mem.write(env,ptr as usize,data).map_err(|e|anyhow::anyhow!(e.to_string()))}
pub mod runtime;pub mod network;pub mod dynamic;
#[unsafe(no_mangle)]pub extern "C" fn poyomi_engine_request(input:*const std::ffi::c_char,callback:Option<libs::HostCallback>,context:*mut std::ffi::c_void)->*mut std::ffi::c_char{let result=std::panic::catch_unwind(||->anyhow::Result<serde_json::Value>{if input.is_null(){anyhow::bail!("Request missing")};let text=unsafe{std::ffi::CStr::from_ptr(input)}.to_str()?;let input=serde_json::from_str(text)?;runtime::request(&input,callback,context as usize)});let value=match result{Ok(Ok(v))=>serde_json::json!({"result":v}),Ok(Err(e))=>serde_json::json!({"error":e.to_string()}),Err(_)=>serde_json::json!({"error":"Source engine failed safely"})};std::ffi::CString::new(value.to_string()).unwrap().into_raw()}
#[unsafe(no_mangle)]pub unsafe extern "C" fn poyomi_engine_free(value:*mut std::ffi::c_char){if !value.is_null(){drop(unsafe{std::ffi::CString::from_raw(value)})}}
#[unsafe(no_mangle)]pub extern "C" fn poyomi_engine_cancel(){runtime::cancel()}
