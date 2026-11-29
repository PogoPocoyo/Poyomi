// Adapted from the MIT-licensed aidoku-rs test runner. See vendor/source.json.
use crate::{FFIResult, Ptr, Rid, WasmEnv, libs::StoreItem};
use boa_engine::{JsString, Source};
use crate::FunctionEnvMut;

enum Result {
	// Success,
	#[allow(clippy::enum_variant_names)]
	MissingResult,
	InvalidContext,
	InvalidString,
	// InvalidHandler,
	// InvalidRequest,
	// InvalidRuleList,
	// FailedEncoding,
	// MissingCookie,
}

impl From<Result> for i32 {
	fn from(result: Result) -> Self {
		match result {
			// Result::Success => 0,
			Result::MissingResult => -1,
			Result::InvalidContext => -2,
			Result::InvalidString => -3,
			// Result::InvalidHandler => -4,
			// Result::InvalidRequest => -5,
			// Result::InvalidRuleList => -6,
			// Result::FailedEncoding => -7,
			// Result::MissingCookie => -8,
		}
	}
}

pub fn context_create(mut env: FunctionEnvMut<WasmEnv>) -> Rid {
	let mut context = boa_engine::Context::default();
 context.runtime_limits_mut().set_loop_iteration_limit(1_000_000);
 context.runtime_limits_mut().set_recursion_limit(256);
	env.data_mut()
		.store
		.store(StoreItem::JsContext(Box::new(context)))
}
pub fn context_eval(
	mut env: FunctionEnvMut<WasmEnv>,
	rid: Rid,
	string_ptr: Ptr,
	len: u32,
) -> FFIResult {
	let Ok(string) = env.data().read_string(&env, string_ptr, len) else {
		return Result::InvalidString.into();
	};
	let Some(context) = env
		.data_mut()
		.store
		.get_mut(rid)
		.and_then(|item| item.as_js_context())
	else {
		return Result::InvalidContext.into();
	};
	let src = Source::from_bytes(&string);
	let Ok(result) = context.eval(src) else {
		return Result::MissingResult.into();
	};
	let Some(result_string) = result
		.to_string(context)
		.ok()
		.and_then(|s| s.to_std_string().ok())
	else {
		return Result::MissingResult.into();
	};
	env.data_mut().store.store(StoreItem::String(result_string))
}
pub fn context_eval_async(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,string_ptr:u32,len:u32)->FFIResult {
 let Ok(script)=env.data().read_string(&env,string_ptr,len) else{return -3};let Some(context)=env.data_mut().store.get_mut(rid).and_then(|v|v.as_js_context())else{return -2};let Ok(mut value)=context.eval(Source::from_bytes(&script))else{return -1};
 if let Some(object)=value.as_object(){if let Ok(promise)=boa_engine::object::builtins::JsPromise::from_object(object.clone()){if context.run_jobs().is_err(){return -1}value=match promise.state(){boa_engine::builtins::promise::PromiseState::Fulfilled(v)=>v,_=>return -1};}}
 let Ok(text)=value.to_string(context).and_then(|s|s.to_std_string().map_err(|_|boa_engine::JsNativeError::typ().with_message("Invalid string").into()))else{return -1};env.data_mut().store.store(StoreItem::String(text))
}

pub fn context_get(
	mut env: FunctionEnvMut<WasmEnv>,
	rid: Rid,
	string_ptr: u32,
	len: u32,
) -> FFIResult {
	let Ok(string) = env.data().read_string(&env, string_ptr, len) else {
		return Result::InvalidString.into();
	};
	let Some(context) = env
		.data_mut()
		.store
		.get_mut(rid)
		.and_then(|item| item.as_js_context())
	else {
		return Result::InvalidContext.into();
	};
	let key: JsString = string.into();
	let Ok(result) = context.global_object().get(key, context) else {
		return Result::MissingResult.into();
	};
	let Some(result_string) = result
		.to_string(context)
		.ok()
		.and_then(|s| s.to_std_string().ok())
	else {
		return Result::MissingResult.into();
	};
	env.data_mut().store.store(StoreItem::String(result_string))
}

fn host_result(env:&mut FunctionEnvMut<WasmEnv>,op:&str,rid:i32,extra:serde_json::Value)->serde_json::Value{let mut request=extra;request["operation"]=serde_json::json!(op);request["view"]=serde_json::json!(rid);env.data().host(request).unwrap_or_else(|e|serde_json::json!({"error":e.to_string()}))}
pub fn webview_create(mut env:FunctionEnvMut<WasmEnv>)->Rid{host_result(&mut env,"webview.create",0,serde_json::json!({}))["id"].as_i64().unwrap_or(-1) as i32}
pub fn webview_set_rule_list(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32)->FFIResult{let Ok(script)=env.data().read_string(&env,ptr,len)else{return -3};if host_result(&mut env,"webview.rules",rid,serde_json::json!({"rules":script}))["error"].is_null(){0}else{-6}}
pub fn webview_load(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,request:Rid)->FFIResult{use base64::{Engine as _,engine::general_purpose::STANDARD};let Some(r)=env.data_mut().store.get_mut(request).and_then(|i|i.as_request())else{return -5};let headers=r.headers.iter().filter_map(|(k,v)|v.to_str().ok().map(|v|(k.as_str().to_owned(),v.to_owned()))).collect::<std::collections::HashMap<_,_>>();let body=r.body.as_ref().map(|v|STANDARD.encode(v));let data=serde_json::json!({"url":r.url.as_ref().map(|u|u.as_str()),"headers":headers,"body":body});if host_result(&mut env,"webview.load",rid,data)["error"].is_null(){0}else{-5}}
pub fn webview_load_html(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32,url_ptr:u32,url_len:u32)->FFIResult{let Ok(html)=env.data().read_string(&env,ptr,len)else{return -3};let url=env.data().read_string(&env,url_ptr,url_len).unwrap_or_default();if host_result(&mut env,"webview.html",rid,serde_json::json!({"html":html,"url":url}))["error"].is_null(){0}else{-3}}
pub fn webview_wait_for_load(mut env:FunctionEnvMut<WasmEnv>,rid:Rid)->FFIResult{if host_result(&mut env,"webview.wait",rid,serde_json::json!({}))["error"].is_null(){0}else{-1}}
fn eval_view(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32,async_:bool)->FFIResult{let Ok(script)=env.data().read_string(&env,ptr,len)else{return -3};let result=host_result(&mut env,if async_{"webview.evalAsync"}else{"webview.eval"},rid,serde_json::json!({"script":script}));if let Some(s)=result["value"].as_str(){env.data_mut().store.store(StoreItem::String(s.to_owned()))}else{-1}}
pub fn webview_eval(env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32)->FFIResult{eval_view(env,rid,ptr,len,false)}
pub fn webview_eval_async(env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32)->FFIResult{eval_view(env,rid,ptr,len,true)}
pub fn webview_add_user_script(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32,end:i32,main:i32)->FFIResult{let Ok(script)=env.data().read_string(&env,ptr,len)else{return -3};if host_result(&mut env,"webview.script",rid,serde_json::json!({"script":script,"end":end!=0,"main":main!=0}))["error"].is_null(){0}else{-1}}
#[derive(serde::Serialize)]struct Cookie{name:String,value:String,expires_date:Option<i64>,domain:String,path:String,is_secure:bool,is_http_only:bool}
pub fn webview_get_cookies(mut env:FunctionEnvMut<WasmEnv>,rid:Rid)->FFIResult{let result=host_result(&mut env,"webview.cookies",rid,serde_json::json!({}));let Some(cookies)=result["cookies"].as_array()else{return -1};let cookies=cookies.iter().map(|c|Cookie{name:c["name"].as_str().unwrap_or("").into(),value:c["value"].as_str().unwrap_or("").into(),expires_date:c["expires_date"].as_i64(),domain:c["domain"].as_str().unwrap_or("").into(),path:c["path"].as_str().unwrap_or("/").into(),is_secure:c["is_secure"].as_bool().unwrap_or(false),is_http_only:c["is_http_only"].as_bool().unwrap_or(false)}).collect::<Vec<_>>();env.data_mut().store.store_encoded(&cookies).unwrap_or(-7)}
pub fn webview_delete_cookie(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,np:u32,nl:u32,vp:u32,vl:u32,dp:u32,dl:u32)->FFIResult{let name=env.data().read_string(&env,np,nl).unwrap_or_default();let value=env.data().read_string(&env,vp,vl).unwrap_or_default();let domain=env.data().read_string(&env,dp,dl).unwrap_or_default();if host_result(&mut env,"webview.deleteCookie",rid,serde_json::json!({"name":name,"value":value,"domain":domain}))["error"].is_null(){0}else{-1}}
