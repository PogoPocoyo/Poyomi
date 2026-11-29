use anyhow::{Result,anyhow};
use wasmi::{Memory,AsContext};
mod defaults; mod html; mod net; mod store;
pub use defaults::*;pub use html::*;pub use net::*;pub use store::*;
pub type Rid=i32;pub type FFIResult=i32;pub type Ptr=u32;
pub type HostCallback=extern "C" fn(*const std::ffi::c_char,*mut std::ffi::c_void)->*mut std::ffi::c_char;
pub struct WasmEnv {pub memory:Option<Memory>,pub store:GlobalStore,pub defaults:UserDefaults,pub stdout:String,pub partial:Option<aidoku::Manga>,pub limits:wasmi::StoreLimits,pub callback:Option<HostCallback>,pub context:usize,pub cancelled:std::sync::Arc<std::sync::atomic::AtomicBool>,pub rate_next:std::time::Instant,pub rate_interval:std::time::Duration,pub challenge:Option<String>,pub collecting_home:bool,pub home_partial:Option<aidoku::HomeLayout>}
impl Default for WasmEnv{fn default()->Self{Self{memory:None,store:GlobalStore::new(),defaults:UserDefaults::new(),stdout:String::new(),partial:None,limits:wasmi::StoreLimitsBuilder::new().memory_size(96*1024*1024).table_elements(100000).instances(1).build(),callback:None,context:0,cancelled:Default::default(),rate_next:std::time::Instant::now(),rate_interval:std::time::Duration::ZERO,challenge:None,collecting_home:false,home_partial:None}}}
impl WasmEnv {
 pub fn new()->Self{Self::default()}
 pub fn read_bytes(&self,store:impl AsContext<Data=Self>,ptr:u32,len:u32)->Result<Vec<u8>>{if len>32*1024*1024{return Err(anyhow!("Buffer too large"))}let mut bytes=vec![0;len as usize];self.memory.ok_or(anyhow!("Memory not initialized"))?.read(store,ptr as usize,&mut bytes).map_err(|e|anyhow!(e.to_string()))?;Ok(bytes)}
 pub fn read_u32(&self,store:impl AsContext<Data=Self>,ptr:u32)->Result<u32>{Ok(u32::from_le_bytes(self.read_bytes(store,ptr,4)?.try_into().unwrap()))}
 pub fn read_item_bytes(&self,store:impl AsContext<Data=Self>,ptr:u32)->Result<Vec<u8>>{let store=store.as_context();let len=self.read_u32(&store,ptr)?;if len<8{return Err(anyhow!("Invalid result length"))}self.read_bytes(store,ptr.checked_add(8).ok_or(anyhow!("Pointer overflow"))?,len-8)}
 pub fn read_string(&self,store:impl AsContext<Data=Self>,ptr:u32,len:u32)->Result<String>{Ok(String::from_utf8(self.read_bytes(store,ptr,len)?)?)}
 pub fn write_buffer(&self,store:impl wasmi::AsContextMut<Data=Self>,ptr:u32,bytes:&[u8])->Result<()>{self.memory.ok_or(anyhow!("Memory not initialized"))?.write(store,ptr as usize,bytes).map_err(|e|anyhow!(e.to_string()))}
 pub fn read_values<T:bytemuck::Pod>(&self,store:impl AsContext<Data=Self>,ptr:u32,len:u32)->Result<Vec<T>>{let size=len.checked_mul(std::mem::size_of::<T>() as u32).ok_or(anyhow!("Length overflow"))?;let data=self.read_bytes(store,ptr,size)?;Ok(data.chunks_exact(std::mem::size_of::<T>()).map(bytemuck::pod_read_unaligned).collect())}
 pub fn write_values<T:bytemuck::Pod>(&self,store:impl wasmi::AsContextMut<Data=Self>,ptr:u32,values:Vec<T>)->Result<()>{self.write_buffer(store,ptr,bytemuck::cast_slice(&values))}
 pub fn write_stdout(&mut self,s:&str){if self.stdout.len()<64*1024{self.stdout.push_str(s)}}
 pub fn host(&self,value:serde_json::Value)->Result<serde_json::Value>{use std::ffi::{CString,CStr};let callback=self.callback.ok_or(anyhow!("Native host unavailable"))?;let s=CString::new(value.to_string())?;let result=callback(s.as_ptr(),self.context as *mut _);if result.is_null(){return Err(anyhow!("Native host failed"))}let text=unsafe{CStr::from_ptr(result)}.to_str()?.to_owned();unsafe{free(result as *mut _)};Ok(serde_json::from_str(&text)?)}
}

unsafe extern "C" {fn free(ptr:*mut std::ffi::c_void);}
