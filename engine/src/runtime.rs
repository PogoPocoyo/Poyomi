use crate::{imports,libs::*,WasmEnv};
use anyhow::{Result,anyhow,bail};use serde::{Serialize,Deserialize,de::DeserializeOwned};use serde_json::{Value,json};use std::{path::{Path,PathBuf},collections::HashMap,sync::{Arc,atomic::{AtomicBool,Ordering}}};use wasmi::{Engine,Config,Module,Store,Linker,Instance,Val};use aidoku::{Manga,Chapter,Listing,Page,FilterValue};
#[derive(Serialize,Deserialize)]struct MangaPage{entries:Vec<Manga>,has_next_page:bool}
pub struct Runtime{store:Store<WasmEnv>,instance:Instance,directory:PathBuf,pub metadata:Value,base:Option<Option<url::Url>>}
impl Runtime{
 pub fn load(directory:&Path,callback:Option<HostCallback>,context:usize,cancelled:Arc<AtomicBool>)->Result<Self>{
  let meta:Value=serde_json::from_slice(&std::fs::read(directory.join("source.json"))?)?;let wasm=std::fs::read(directory.join("main.wasm"))?;if wasm.len()>16*1024*1024{bail!("Source module exceeds 16 MiB")}
  let mut config=Config::default();config.consume_fuel(true);let engine=Engine::new(&config);let module=Module::new(&engine,&wasm[..])?;let mut linker=Linker::<WasmEnv>::new(&engine);imports::generate_imports(&mut linker)?;
  let mut env=WasmEnv::new();env.callback=callback;env.context=context;env.cancelled=cancelled;env.defaults=std::fs::read(directory.join("defaults.json")).ok().and_then(|s|serde_json::from_slice(&s).ok()).unwrap_or_default();
  if let Ok(bytes)=std::fs::read(directory.join("settings.json")){if let Ok(settings)=serde_json::from_slice::<Value>(&bytes){seed_defaults(&mut env.defaults,&settings)}}
  if env.defaults.get("languages").is_none(){env.defaults.set("languages".into(),DefaultValue::StringArray(vec![meta["info"]["languages"].as_array().and_then(|a|a.iter().find(|v|v.as_str()==Some("en")).or(a.first())).and_then(|v|v.as_str()).unwrap_or("en").into()]));}
  let mut store=Store::new(&engine,env);store.limiter(|env|&mut env.limits);store.set_fuel(200_000_000)?;let instance=linker.instantiate(&mut store,&module)?.start(&mut store)?;store.data_mut().memory=Some(instance.get_memory(&store,"memory").ok_or(anyhow!("Source has no memory export"))?);
  instance.get_typed_func::<(),()>(&store,"start")?.call(&mut store,())?;
  Ok(Self{store,instance,directory:directory.into(),metadata:meta,base:None})
 }
 fn descriptor<T:Serialize>(&mut self,v:&T)->Result<i32>{Ok(self.store.data_mut().store.store_encoded(v)?)}
 fn text_descriptor(&mut self,s:&str)->i32{self.store.data_mut().store.store(StoreItem::String(s.to_owned()))}
 fn bytes(&mut self,name:&str,args:&[i32])->Result<Vec<u8>>{if self.store.data().cancelled.load(Ordering::Relaxed){bail!("Cancelled")};self.store.set_fuel(5_000_000)?;let function=self.instance.get_func(&self.store,name).ok_or(anyhow!("This source does not provide {name}"))?;let args=args.iter().map(|v|Val::I32(*v)).collect::<Vec<_>>();let mut out=[Val::I32(0)];let started=std::time::Instant::now();let mut budget=1_000_000_000u64;let mut call=function.call_resumable(&mut self.store,&args,&mut out)?;loop{match call{wasmi::ResumableCall::Finished=>break,wasmi::ResumableCall::HostTrap(trap)=>bail!("Source host error: {}",trap.host_error()),wasmi::ResumableCall::OutOfFuel(paused)=>{if self.store.data().cancelled.load(Ordering::Relaxed){bail!("Cancelled")};if budget<5_000_000||started.elapsed().as_secs()>90||paused.required_fuel()>50_000_000{bail!("Source exceeded its execution budget")};let fuel=5_000_000u64.max(paused.required_fuel());budget=budget.saturating_sub(fuel);self.store.set_fuel(fuel)?;call=paused.resume(&mut self.store,&mut out)?;}}}let ptr=out[0].i32().ok_or(anyhow!("Invalid source result"))?;
  if ptr<=0{bail!("Source returned error {ptr}. {}",self.store.data().stdout)}let mem=self.store.data().memory.unwrap();let mut h=[0;12];mem.read(&self.store,ptr as usize,&mut h).map_err(|e|anyhow!(e.to_string()))?;let len=i32::from_le_bytes(h[..4].try_into().unwrap());let result=if len==-1{let len=u32::from_le_bytes(h[8..12].try_into().unwrap()) as usize;if len<12||len>1024*1024{Err(anyhow!("Invalid source error message"))}else{let mut b=vec![0;len-12];mem.read(&self.store,ptr as usize+12,&mut b).map_err(|e|anyhow!(e.to_string()))?;Err(anyhow!(String::from_utf8_lossy(&b).into_owned()))}}else if len<8||len>32*1024*1024{Err(anyhow!("Invalid source result length"))}else{let mut b=vec![0;(len-8) as usize];mem.read(&self.store,ptr as usize+8,&mut b).map_err(|e|anyhow!(e.to_string()))?;Ok(b)};
  if let Ok(f)=self.instance.get_typed_func::<i32,()>(&self.store,"free_result"){f.call(&mut self.store,ptr)?;}self.store.data_mut().stdout.clear();result
 }
 fn typed<T:DeserializeOwned>(&mut self,name:&str,args:&[i32])->Result<T>{let bytes=self.bytes(name,args)?;Ok(postcard::from_bytes(&bytes).map_err(|e|anyhow!("Source result API is incompatible: {e}"))?)}
 fn run_op(&mut self,args:&Value)->Result<Value>{let op=args["operation"].as_str().unwrap_or("metadata");let value=match op{
  "metadata"=>{let mut meta=self.metadata.clone();meta["preferenceValues"]=self.store.data().defaults.as_json();for name in ["filters","settings"]{meta[name]=std::fs::read(self.directory.join(format!("{name}.json"))).ok().and_then(|b|serde_json::from_slice(&b).ok()).unwrap_or(json!([]));}for (export,field) in [("get_filters","filters"),("get_settings","settings")]{if self.instance.get_func(&self.store,export).is_some(){let bytes=self.bytes(export,&[])?;let dynamic=if field=="filters"{crate::dynamic::filters(&bytes)?}else{crate::dynamic::settings(&bytes)?};let mut combined=meta[field].as_array().cloned().unwrap_or_default();combined.extend(dynamic.as_array().cloned().unwrap_or_default());meta[field]=json!(combined);}}meta["listings"]=json!(self.listings()?);meta["capabilities"]=self.capabilities();meta["baseUrl"]=json!(self.base_url().map(|u|u.to_string()));meta},
  "list"=>self.list(args)?,
  "search"=>{let filters:Vec<FilterValue>=serde_json::from_value(args.get("filters").cloned().unwrap_or(json!([])))?;self.search(args["query"].as_str().unwrap_or(""),args["page"].as_i64().unwrap_or(1) as i32,&filters)?},
  "details"=>{let mut value={self.store.data_mut().partial=None;let manga: Manga=serde_json::from_value(merge(serde_json::to_value(Manga::default())?,args["manga"].clone()))?;let rid=self.descriptor(&manga)?;{let updated=self.typed::<Manga>("get_manga_update",&[rid,1,1])?;let mut merged=self.store.data_mut().partial.take().unwrap_or_default();merged.copy_from(updated);serde_json::to_value(merged)?}};let base=self.base_url();normalize_manga(base.as_ref(),&mut value);value},
  "pages"=>{let mut value={let manga:Manga=serde_json::from_value(merge(serde_json::to_value(Manga::default())?,args["manga"].clone()))?;let chapter:Chapter=serde_json::from_value(merge(serde_json::to_value(Chapter::default())?,args["chapter"].clone()))?;let m=self.descriptor(&manga)?;let c=self.descriptor(&chapter)?;let pages:Vec<Page>=self.typed("get_page_list",&[m,c])?;serde_json::to_value(pages.into_iter().map(|p|match p.content{aidoku::PageContent::Url(url,context)=>json!({"url":url,"context":context}),aidoku::PageContent::Text(text)=>json!({"text":text}),aidoku::PageContent::Image(rid)=>json!({"imageId":rid}),aidoku::PageContent::Zip(url,path)=>json!({"zip":url,"path":path})}).collect::<Vec<_>>())?};let base=self.base_url();normalize_pages(base.as_ref(),&mut value);value},
  "home"=>self.home()?,
  "imageRequest"=>self.image_request_json(args)?,
  "image"=>self.image(args)?,
  "settings"=>{let map=args["values"].as_object().ok_or(anyhow!("Settings must be an object"))?;for (k,v) in map{let val=match v{Value::Bool(v)=>DefaultValue::Bool(*v),Value::Number(n) if n.is_i64()=>DefaultValue::Int(n.as_i64().unwrap() as i32),Value::Number(n)=>DefaultValue::Float(n.as_f64().unwrap_or(0.) as f32),Value::String(v)=>DefaultValue::String(v.clone()),Value::Array(v)=>DefaultValue::StringArray(v.iter().filter_map(|s|s.as_str().map(str::to_owned)).collect()),_=>DefaultValue::Null};self.store.data_mut().defaults.set(k.clone(),val)}json!({"saved":true})},
  _=>bail!("Unknown source operation {op}")};std::fs::write(self.directory.join("defaults.json"),serde_json::to_vec(&self.store.data().defaults)?)?;Ok(value)
 }

 /// Runs one source operation. Any bot-protection challenge hit while doing so is kept for the response envelope.
 pub fn run(&mut self,args:&Value)->Result<Value>{
  self.store.data_mut().challenge=None;
  let result=self.run_op(args);
  let challenge=self.store.data_mut().challenge.take();
  LAST_CHALLENGE.with(|c|*c.borrow_mut()=challenge);
  result
 }
 /// The source's home page. Sources may stream it with partial results (a layout, then one section at a time);
 /// the returned layout wins when it has sections, otherwise the accumulated partial layout is used.
 fn home(&mut self)->Result<Value>{
  if !self.has("get_home"){bail!("This source does not provide a home page")}
  {let env=self.store.data_mut();env.home_partial=None;env.collecting_home=true;}
  let result=self.typed::<aidoku::HomeLayout>("get_home",&[]);
  let partial={let env=self.store.data_mut();env.collecting_home=false;env.home_partial.take()};
  let layout=match result{
   Ok(layout) if !layout.components.is_empty()=>layout,
   Ok(layout)=>partial.unwrap_or(layout),
   Err(error)=>match partial{Some(p) if !p.components.is_empty()=>p,_=>return Err(error)},
  };
  let mut value=serde_json::to_value(layout)?;let base=self.base_url();normalize_home(base.as_ref(),&mut value);Ok(value)
 }
 fn has(&self,name:&str)->bool{self.instance.get_func(&self.store,name).is_some()}
 /// Which optional SDK traits the source implements, derived from its wasm exports.
 fn capabilities(&self)->Value{json!({
  "providesListings":self.has("get_manga_list"),"dynamicListings":self.has("get_listings"),"providesHome":self.has("get_home"),
  "providesImageRequests":self.has("get_image_request"),"processesPages":self.has("process_page_image"),
  "processesCovers":self.has("process_cover_image"),"providesBaseUrl":self.has("get_base_url")})}
 /// Static listings from source.json followed by dynamic ones from `get_listings`, as the Aidoku app combines them.
 fn listings(&mut self)->Result<Vec<Value>>{
  let mut combined=self.metadata["listings"].as_array().cloned().unwrap_or_default();
  if self.has("get_listings"){let list:Vec<Listing>=self.typed("get_listings",&[])?;
   for item in serde_json::to_value(list)?.as_array().cloned().unwrap_or_default(){if !combined.iter().any(|v|v["id"]==item["id"]){combined.push(item)}}}
  Ok(combined)
 }
 /// The source's base URL: `get_base_url` when provided, otherwise source.json `info.url` / `info.urls[0]`.
 fn base_url(&mut self)->Option<url::Url>{
  if let Some(cached)=&self.base{return cached.clone()}
  let dynamic=if self.has("get_base_url"){self.typed::<String>("get_base_url",&[]).ok()}else{None};
  let raw=dynamic.or_else(||self.metadata["info"]["url"].as_str().map(str::to_owned))
   .or_else(||self.metadata["info"]["urls"].as_array().and_then(|a|a.first()).and_then(|v|v.as_str()).map(str::to_owned));
  let parsed=raw.and_then(|r|url::Url::parse(&r).ok());self.base=Some(parsed.clone());parsed
 }
 fn resolve(&mut self,raw:&str)->String{let base=self.base_url();resolve_url(base.as_ref(),raw)}
 fn search(&mut self,query:&str,page:i32,filters:&[FilterValue])->Result<Value>{
  let q=self.text_descriptor(query);let f=self.descriptor(&filters.to_vec())?;
  let mut value=serde_json::to_value(self.typed::<MangaPage>("get_search_manga_list",&[q,page,f])?)?;
  let base=self.base_url();normalize_page_result(base.as_ref(),&mut value);Ok(value)
 }
 /// Lists manga. Without an explicit listing this uses the source's first listing, and a source with none is browsed
 /// through an empty search — the Aidoku app's rule. Listing ids are never invented.
 fn list(&mut self,args:&Value)->Result<Value>{
  let page=args["page"].as_i64().unwrap_or(1) as i32;
  let listing=match args.get("listing").filter(|v|!v.is_null()){Some(l)=>Some(l.clone()),None=>self.listings()?.into_iter().next()};
  let Some(listing)=listing else{return self.search("",page,&[])};
  let id=listing["id"].as_str().ok_or(anyhow!("Listing id missing"))?.to_owned();
  let listing:Listing=serde_json::from_value(merge(json!({"id":id,"name":id,"kind":"Default"}),listing))?;
  let rid=self.descriptor(&listing)?;
  let mut value=serde_json::to_value(self.typed::<MangaPage>("get_manga_list",&[rid,page])?)?;
  let base=self.base_url();normalize_page_result(base.as_ref(),&mut value);Ok(value)
 }
 /// Builds the request for an image: the source's `get_image_request` when provided, otherwise a plain GET.
 fn build_image_request(&mut self,url:&str,context:&Value)->Result<NetRequest>{
  let mut request=NetRequest::new(HttpMethod::Get);request.url=Some(url.parse().map_err(|e|anyhow!("Invalid image URL {url}: {e}"))?);
  if self.has("get_image_request"){
   let u=self.descriptor(&url.to_owned())?;
   let ctx=if context.is_null(){-1}else{let context:aidoku::PageContext=serde_json::from_value(context.clone())?;self.descriptor(&context)?};
   let rid:i32=self.typed("get_image_request",&[u,ctx])?;
   let item=self.store.data_mut().store.get_mut(rid).ok_or(anyhow!("Invalid image request"))?;
   let r=item.as_request().ok_or(anyhow!("Invalid image request"))?;
   request.url=r.url.clone();request.headers=r.headers.clone();request.method=r.method;request.body=r.body.clone();
  }
  Ok(request)
 }
 /// Returns the image request (URL, method, headers, body) so the app can fetch it itself, concurrently.
 fn image_request_json(&mut self,args:&Value)->Result<Value>{use base64::{Engine as _,engine::general_purpose::STANDARD};
  let raw=args["url"].as_str().ok_or(anyhow!("Image URL missing"))?;let url=self.resolve(raw);
  let r=self.build_image_request(&url,&args["context"])?;
  let headers:serde_json::Map<String,Value>=r.headers.iter().filter_map(|(k,v)|v.to_str().ok().map(|v|(k.as_str().to_owned(),json!(v)))).collect();
  Ok(json!({"url":r.url.map(|u|u.to_string()).unwrap_or(url),"method":method_name(&r.method),"headers":headers,"body":r.body.as_ref().map(|b|STANDARD.encode(b))}))
 }
 fn image(&mut self,args:&Value)->Result<Value>{use base64::{Engine as _,engine::general_purpose::STANDARD};
  if let Some(id)=args["imageId"].as_i64(){return self.png(id as i32)}
  let raw=args["url"].as_str().or(args["zip"].as_str()).ok_or(anyhow!("Image URL missing"))?;let url=self.resolve(raw);let request=self.build_image_request(&url,&args["context"])?;
  let response=crate::network::perform(self.store.data_mut(),&request)?;if !response.status.is_success(){bail!("Image returned HTTP {}",response.status)}
  if args["zip"].is_string(){use std::io::{Cursor,Read};let mut zip=zip::ZipArchive::new(Cursor::new(response.data))?;let name=args["path"].as_str().ok_or(anyhow!("ZIP image path missing"))?;let mut file=zip.by_name(name)?;if file.size()>32*1024*1024{bail!("ZIP page is too large")};let mut bytes=Vec::new();file.by_ref().take(32*1024*1024+1).read_to_end(&mut bytes)?;return Ok(json!({"mime":"image/png","data":STANDARD.encode(to_png(&image::load_from_memory(&bytes)?.to_rgba8())?)}))}
  let processor=if args["kind"]=="page"{"process_page_image"}else{"process_cover_image"};
  if self.instance.get_func(&self.store,processor).is_some(){let decoded=image::load_from_memory(&response.data)?.to_rgba8();if decoded.width() as u64*decoded.height() as u64>16_000_000{bail!("Processed image exceeds pixel limit")};let id=self.store.data_mut().store.store(StoreItem::ImageData(ImageData{width:decoded.width() as i32,height:decoded.height() as i32,data:decoded.into_raw()}));let headers=response.headers.iter().filter_map(|(k,v)|v.to_str().ok().map(|v|(k.to_string(),v.to_owned()))).collect();let request_headers=request.headers.iter().filter_map(|(k,v)|v.to_str().ok().map(|v|(k.to_string(),v.to_owned()))).collect();let rid=self.descriptor(&ImageResponse{code:response.status.as_u16(),headers,request:ImageRequest{url:request.url.map(|u|u.to_string()),headers:request_headers},image:id})?;let output:i32=if processor=="process_page_image"{let context=if args["context"].is_null(){-1}else{let context:aidoku::PageContext=serde_json::from_value(args["context"].clone())?;self.descriptor(&context)?};self.typed(processor,&[rid,context])?}else{self.typed(processor,&[rid])?};return self.png(output)}
  let mime=response.headers.get("Content-Type").and_then(|h|h.to_str().ok()).unwrap_or("image/jpeg").to_owned();Ok(json!({"mime":mime,"data":STANDARD.encode(response.data)}))
 }
 fn png(&self,id:i32)->Result<Value>{use base64::{Engine as _,engine::general_purpose::STANDARD};let image=self.store.data().store.get(id).and_then(|i|i.as_image_data()).ok_or(anyhow!("Source image reference expired"))?;let rgba=image::RgbaImage::from_raw(image.width as u32,image.height as u32,image.data.clone()).ok_or(anyhow!("Invalid processed image"))?;Ok(json!({"mime":"image/png","data":STANDARD.encode(to_png(&rgba)?)}))}

}
fn merge(mut base:Value,value:Value)->Value{if let (Some(base),Some(value))=(base.as_object_mut(),value.as_object()){base.extend(value.clone())}base}
pub fn install(directory:&Path,bytes:&[u8],expected:&str)->Result<Value>{use std::io::{Cursor,Read};if bytes.len()>16*1024*1024{bail!("Source package too large")}let mut zip=zip::ZipArchive::new(Cursor::new(bytes))?;if zip.len()>64{bail!("Source package has too many members")};let allowed=["source.json","main.wasm","filters.json","settings.json","icon.png"];let temp=directory.with_extension("installing");let _=std::fs::remove_dir_all(&temp);std::fs::create_dir_all(&temp)?;let result=(||{for name in allowed{if let Ok(mut file)=zip.by_name(&format!("Payload/{name}")){if file.size()>32*1024*1024{bail!("Package member exceeds size limit")}let mut data=Vec::new();file.by_ref().take(32*1024*1024+1).read_to_end(&mut data)?;if data.len()>32*1024*1024{bail!("Package member exceeds size limit")}std::fs::write(temp.join(name),data)?}}
 let metadata:Value=serde_json::from_slice(&std::fs::read(temp.join("source.json"))?)?;if metadata["info"]["id"]!=expected{bail!("Package identity does not match the repository entry")};let mut config=Config::default();config.consume_fuel(true);let engine=Engine::new(&config);let wasm=std::fs::read(temp.join("main.wasm"))?;let module=Module::new(&engine,&wasm[..])?;let mut linker=Linker::<WasmEnv>::new(&engine);imports::generate_imports(&mut linker)?;let mut store=Store::new(&engine,WasmEnv::new());store.limiter(|env|&mut env.limits);store.set_fuel(1_000_000)?;linker.instantiate(&mut store,&module)?;
 if directory.exists(){if let Ok(defaults)=std::fs::read(directory.join("defaults.json")){std::fs::write(temp.join("defaults.json"),defaults)?}let previous=directory.with_extension("previous");let _=std::fs::remove_dir_all(&previous);std::fs::rename(directory,&previous)?;if let Err(e)=std::fs::rename(&temp,directory){let _=std::fs::rename(&previous,directory);return Err(e.into())}let _=std::fs::remove_dir_all(previous);}else{std::fs::rename(&temp,directory)?}Ok(metadata)})();if result.is_err(){let _=std::fs::remove_dir_all(&temp);}result}

fn method_name(method:&HttpMethod)->&'static str{match method{HttpMethod::Get=>"GET",HttpMethod::Post=>"POST",HttpMethod::Put=>"PUT",HttpMethod::Head=>"HEAD",HttpMethod::Delete=>"DELETE",HttpMethod::Patch=>"PATCH",HttpMethod::Options=>"OPTIONS",HttpMethod::Connect=>"CONNECT",HttpMethod::Trace=>"TRACE"}}

/// Resolves a possibly relative URL ("/images/a.jpg", "//cdn.example/a.jpg", "a.jpg") against the source base URL.
/// Absolute URLs and empty strings are returned unchanged, as are relative ones when no base URL is known.
pub fn resolve_url(base:Option<&url::Url>,raw:&str)->String{
 let trimmed=raw.trim();
 if trimmed.is_empty()||url::Url::parse(trimmed).is_ok(){return trimmed.to_owned()}
 base.and_then(|b|b.join(trimmed).ok()).map(|u|u.to_string()).unwrap_or_else(||trimmed.to_owned())
}
fn absolutize(base:Option<&url::Url>,value:&mut Value,field:&str){
 let resolved=value.get(field).and_then(|v|v.as_str()).map(|s|resolve_url(base,s));
 if let Some(resolved)=resolved{value[field]=json!(resolved)}
}
pub fn normalize_manga(base:Option<&url::Url>,manga:&mut Value){
 absolutize(base,manga,"cover");absolutize(base,manga,"url");
 if let Some(chapters)=manga.get_mut("chapters").and_then(|c|c.as_array_mut()){for chapter in chapters{absolutize(base,chapter,"url");absolutize(base,chapter,"thumbnail");}}
}
pub fn normalize_page_result(base:Option<&url::Url>,result:&mut Value){
 if let Some(entries)=result.get_mut("entries").and_then(|e|e.as_array_mut()){for manga in entries{normalize_manga(base,manga)}}
}
pub fn normalize_pages(base:Option<&url::Url>,pages:&mut Value){
 if let Some(list)=pages.as_array_mut(){for page in list{absolutize(base,page,"url");absolutize(base,page,"zip");}}
}
/// Merges a streamed home result: a layout replaces the current one; a component replaces the section with the
/// same title (or is appended), matching how the Aidoku app applies partial home results.
pub fn apply_home_partial(current:&mut Option<aidoku::HomeLayout>,partial:aidoku::HomePartialResult){
 match partial{
  aidoku::HomePartialResult::Layout(layout)=>*current=Some(layout),
  aidoku::HomePartialResult::Component(component)=>{
   let layout=current.get_or_insert_with(Default::default);
   match layout.components.iter().position(|c|c.title==component.title){Some(i)=>layout.components[i]=component,None=>layout.components.push(component)}
  }
 }
}
/// Resolves every image and link URL inside a home layout (covers, link images, chapter thumbnails, URL links).
pub fn normalize_home(base:Option<&url::Url>,value:&mut Value){
 match value{
  Value::Object(map)=>{
   for key in ["cover","url","image_url","thumbnail","Url"]{
    let resolved=map.get(key).and_then(|v|v.as_str()).map(|s|resolve_url(base,s));
    if let Some(resolved)=resolved{map.insert(key.to_owned(),json!(resolved));}
   }
   for (_,child) in map.iter_mut(){normalize_home(base,child)}
  }
  Value::Array(items)=>{for item in items{normalize_home(base,item)}}
  _=>{}
 }
}
thread_local!{static LAST_CHALLENGE:std::cell::RefCell<Option<String>>=const{std::cell::RefCell::new(None)};}
/// The bot-protection challenge URL hit by the most recent operation on this thread, if any.
pub fn take_challenge()->Option<String>{LAST_CHALLENGE.with(|c|c.borrow_mut().take())}
thread_local!{static RUNTIMES:std::cell::RefCell<HashMap<String,Runtime>>=std::cell::RefCell::new(HashMap::new());}
static CANCEL:std::sync::OnceLock<Arc<AtomicBool>>=std::sync::OnceLock::new();
pub fn cancel(){CANCEL.get_or_init(Default::default).store(true,Ordering::Relaxed)}
pub fn request(input:&Value,callback:Option<HostCallback>,context:usize)->Result<Value>{LAST_CHALLENGE.with(|c|c.borrow_mut().take());let cancelled=CANCEL.get_or_init(Default::default).clone();cancelled.store(false,Ordering::Relaxed);let directory=Path::new(input["directory"].as_str().ok_or(anyhow!("Source directory missing"))?);match input["op"].as_str().unwrap_or("run"){"install"=>{let bytes=std::fs::read(input["packagePath"].as_str().ok_or(anyhow!("Package path missing"))?)?;let result=install(directory,&bytes,input["sourceID"].as_str().unwrap_or(""))?;RUNTIMES.with(|r|r.borrow_mut().clear());Ok(result)},"run"=>RUNTIMES.with(|r|{let mut r=r.borrow_mut();let key=directory.to_string_lossy().into_owned();if !r.contains_key(&key){if r.len()>=2{r.clear()}r.insert(key.clone(),Runtime::load(directory,callback,context,cancelled)?);}let result=r.get_mut(&key).unwrap().run(input);if input["operation"]=="settings"||result.is_err(){r.remove(&key);}result}),_=>bail!("Unknown runtime request")}}

fn seed_defaults(defaults:&mut UserDefaults,node:&Value){if let Some(items)=node.as_array(){for item in items{seed_defaults(defaults,item)}}if let Some(items)=node.get("items"){seed_defaults(defaults,items)}if let(Some(key),Some(v))=(node["key"].as_str(),node.get("default")){if defaults.get(key).is_some(){return}let value=match v{Value::Bool(v)=>DefaultValue::Bool(*v),Value::Number(v) if v.is_i64()=>DefaultValue::Int(v.as_i64().unwrap() as i32),Value::Number(v)=>DefaultValue::Float(v.as_f64().unwrap_or(0.) as f32),Value::String(v)=>DefaultValue::String(v.clone()),Value::Array(v)=>DefaultValue::StringArray(v.iter().filter_map(|v|v.as_str().map(str::to_owned)).collect()),_=>DefaultValue::Null};defaults.set(key.to_owned(),value)}}

#[derive(Serialize)]struct ImageRequest{url:Option<String>,headers:aidoku::HashMap<String,String>}
#[derive(Serialize)]struct ImageResponse{code:u16,headers:aidoku::HashMap<String,String>,request:ImageRequest,image:i32}
fn to_png(image:&image::RgbaImage)->Result<Vec<u8>>{let mut data=std::io::Cursor::new(Vec::new());image.write_to(&mut data,image::ImageFormat::Png)?;Ok(data.into_inner())}

#[cfg(test)]mod tests{
 use super::*;

 fn component(title:&str,entries:usize)->aidoku::HomeComponent{
  aidoku::HomeComponent{title:Some(title.into()),subtitle:None,value:aidoku::HomeComponentValue::Scroller{entries:(0..entries).map(|i|aidoku::Link{title:format!("{title} {i}"),..Default::default()}).collect(),listing:None}}
 }
 #[test]fn home_partials_merge_like_aidoku(){
  let mut home=None;
  apply_home_partial(&mut home,aidoku::HomePartialResult::Layout(aidoku::HomeLayout{components:vec![component("Popular",0),component("Latest",0)]}));
  apply_home_partial(&mut home,aidoku::HomePartialResult::Component(component("Latest",3)));
  apply_home_partial(&mut home,aidoku::HomePartialResult::Component(component("New",1)));
  let home=home.unwrap();
  assert_eq!(home.components.iter().map(|c|c.title.clone().unwrap()).collect::<Vec<_>>(),["Popular","Latest","New"]);
  assert!(matches!(&home.components[1].value,aidoku::HomeComponentValue::Scroller{entries,..} if entries.len()==3));
 }
 #[test]fn home_urls_are_resolved(){
  let base=url::Url::parse("https://comix.to/").unwrap();
  let mut home=json!({"components":[{"title":"Hot","subtitle":null,"value":{"Scroller":{"entries":[
   {"title":"A","subtitle":null,"image_url":"/images/a.jpg","value":{"Manga":{"key":"a","title":"A","cover":"/images/a.jpg","url":"/title/a"}}},
   {"title":"Site","subtitle":null,"image_url":null,"value":{"Url":"/news"}}],"listing":null}}}]});
  normalize_home(Some(&base),&mut home);
  let entries=&home["components"][0]["value"]["Scroller"]["entries"];
  assert_eq!(entries[0]["image_url"],json!("https://comix.to/images/a.jpg"));
  assert_eq!(entries[0]["value"]["Manga"]["cover"],json!("https://comix.to/images/a.jpg"));
  assert_eq!(entries[0]["value"]["Manga"]["url"],json!("https://comix.to/title/a"));
  assert_eq!(entries[1]["value"]["Url"],json!("https://comix.to/news"));
  assert_eq!(entries[1]["image_url"],Value::Null);
 }
 #[test]fn home_requires_the_source_to_provide_one(){
  let root=fixture_with("nohome",r#"{"info":{"id":"en.test"}}"#,SEARCH_OK);
  let mut runtime=Runtime::load(&root,None,0,Default::default()).unwrap();
  assert!(runtime.run(&json!({"operation":"home"})).unwrap_err().to_string().contains("home page"));
  let _=std::fs::remove_dir_all(root);
 }
 #[test]fn home_returns_the_sources_layout(){
  // An empty HomeLayout result buffer: total length 9 (8-byte header + postcard [0 components]).
  let body=format!(r#"{SEARCH_OK} (data (i32.const 64) "\09\00\00\00\00\00\00\00\00") (func (export "get_home") (result i32) i32.const 64)"#);
  let root=fixture_with("home",r#"{"info":{"id":"en.test"}}"#,&body);
  let mut runtime=Runtime::load(&root,None,0,Default::default()).unwrap();
  assert_eq!(runtime.run(&json!({"operation":"home"})).unwrap(),json!({"components":[]}));
  let meta=runtime.run(&json!({"operation":"metadata"})).unwrap();
  assert_eq!(meta["capabilities"]["providesHome"],json!(true));
  let _=std::fs::remove_dir_all(root);
 }

 // A MangaPageResult result buffer at offset 16: total length 10 (8-byte header + postcard payload [0 entries, has_next_page]).
 const PAGE_HAS_NEXT:&str=r#"(data (i32.const 16) "\0a\00\00\00\00\00\00\00\00\01")"#;
 fn fixture_with(name:&str,source_json:&str,body:&str)->PathBuf{let root=std::env::temp_dir().join(format!("poyomi-{}-{}",name,std::process::id()));let _=std::fs::remove_dir_all(&root);std::fs::create_dir_all(&root).unwrap();std::fs::write(root.join("source.json"),source_json).unwrap();std::fs::write(root.join("main.wasm"),wat::parse_str(format!("(module (memory (export \"memory\") 1) {PAGE_HAS_NEXT} (func (export \"start\")) (func (export \"free_result\") (param i32)) {body})")).unwrap()).unwrap();root}
 const SEARCH_OK:&str=r#"(func (export "get_search_manga_list") (param i32 i32 i32) (result i32) i32.const 16)"#;
 const SEARCH_FAILS:&str=r#"(func (export "get_search_manga_list") (param i32 i32 i32) (result i32) i32.const 0)"#;
 const LIST_OK:&str=r#"(func (export "get_manga_list") (param i32 i32) (result i32) i32.const 16)"#;
 const LIST_FAILS:&str=r#"(func (export "get_manga_list") (param i32 i32) (result i32) i32.const 0)"#;

 #[test]fn list_without_any_listing_browses_with_empty_search_instead_of_inventing_one(){
  let root=fixture_with("nolistings",r#"{"info":{"id":"en.test","url":"https://example.com"}}"#,&format!("{SEARCH_OK} {LIST_FAILS}"));
  let mut runtime=Runtime::load(&root,None,0,Default::default()).unwrap();
  let value=runtime.run(&json!({"operation":"list","page":1})).expect("falls back to search");
  assert_eq!(value["has_next_page"],json!(true));
  let _=std::fs::remove_dir_all(root);
 }
 #[test]fn list_without_explicit_listing_uses_the_sources_first_listing(){
  let root=fixture_with("firstlisting",r#"{"info":{"id":"en.test"},"listings":[{"id":"Trending Webtoon"}]}"#,&format!("{SEARCH_FAILS} {LIST_OK}"));
  let mut runtime=Runtime::load(&root,None,0,Default::default()).unwrap();
  let value=runtime.run(&json!({"operation":"list","page":1})).expect("uses get_manga_list with the first listing");
  assert_eq!(value["has_next_page"],json!(true));
  // A listing with only an id (as Comix declares them) must still decode: its name defaults to the id.
  assert!(runtime.run(&json!({"operation":"list","page":1,"listing":{"id":"Trending Webtoon"}})).is_ok());
  let _=std::fs::remove_dir_all(root);
 }
 #[test]fn metadata_reports_capabilities_listings_and_base_url(){
  let root=fixture_with("caps",r#"{"info":{"id":"en.test","url":"https://example.com/"},"listings":[{"id":"hot","name":"Hot"}]}"#,&format!("{SEARCH_OK} {LIST_OK}"));
  let mut runtime=Runtime::load(&root,None,0,Default::default()).unwrap();
  let meta=runtime.run(&json!({"operation":"metadata"})).unwrap();
  assert_eq!(meta["listings"],json!([{"id":"hot","name":"Hot"}]));
  assert_eq!(meta["capabilities"]["providesListings"],json!(true));
  assert_eq!(meta["capabilities"]["providesHome"],json!(false));
  assert_eq!(meta["capabilities"]["providesImageRequests"],json!(false));
  assert_eq!(meta["baseUrl"],json!("https://example.com/"));
  let _=std::fs::remove_dir_all(root);
 }
 #[test]fn image_request_resolves_relative_urls_against_the_base_url(){
  let root=fixture_with("imagereq",r#"{"info":{"id":"en.test","url":"https://comix.example"}}"#,SEARCH_OK);
  let mut runtime=Runtime::load(&root,None,0,Default::default()).unwrap();
  let request=runtime.run(&json!({"operation":"imageRequest","url":"/images/covers/a@280.jpg"})).unwrap();
  assert_eq!(request["url"],json!("https://comix.example/images/covers/a@280.jpg"));
  assert_eq!(request["method"],json!("GET"));
  let _=std::fs::remove_dir_all(root);
 }
 #[test]fn relative_urls_resolve_against_the_source_base_url(){
  let base=url::Url::parse("https://comix.to").unwrap();
  assert_eq!(resolve_url(Some(&base),"/images/covers/3b/f2/x@280.jpg"),"https://comix.to/images/covers/3b/f2/x@280.jpg");
  assert_eq!(resolve_url(Some(&base),"//cdn.example.com/a.png"),"https://cdn.example.com/a.png");
  assert_eq!(resolve_url(Some(&base),"https://uploads.mangadex.org/covers/a.jpg"),"https://uploads.mangadex.org/covers/a.jpg");
  assert_eq!(resolve_url(None,"/images/a.jpg"),"/images/a.jpg");
  assert_eq!(resolve_url(Some(&base),""),"");
 }
 #[test]fn manga_pages_and_results_are_normalized(){
  let base=url::Url::parse("https://site.example/").unwrap();
  let mut result=json!({"entries":[{"key":"a","title":"A","cover":"/c/a.jpg","url":"/title/a","chapters":[{"key":"1","url":"/ch/1","thumbnail":null}]}],"has_next_page":false});
  normalize_page_result(Some(&base),&mut result);
  assert_eq!(result["entries"][0]["cover"],json!("https://site.example/c/a.jpg"));
  assert_eq!(result["entries"][0]["url"],json!("https://site.example/title/a"));
  assert_eq!(result["entries"][0]["chapters"][0]["url"],json!("https://site.example/ch/1"));
  assert_eq!(result["entries"][0]["chapters"][0]["thumbnail"],Value::Null);
  let mut pages=json!([{"url":"img/1.webp","context":null},{"text":"hi"}]);
  normalize_pages(Some(&base),&mut pages);
  assert_eq!(pages[0]["url"],json!("https://site.example/img/1.webp"));
  assert!(pages[1].get("url").is_none());
 }
 fn fixture(name:&str,body:&str)->PathBuf{let root=std::env::temp_dir().join(format!("poyomi-{}-{}",name,std::process::id()));let _=std::fs::remove_dir_all(&root);std::fs::create_dir_all(&root).unwrap();std::fs::write(root.join("source.json"),br#"{"info":{"id":"en.test","languages":["en"]},"listings":[{"id":"all","name":"All"}]}"#).unwrap();std::fs::write(root.join("main.wasm"),wat::parse_str(format!("(module (memory (export \"memory\") 1) (func (export \"start\")) (func (export \"free_result\") (param i32)) {body})")).unwrap()).unwrap();root}
 #[test]fn memory_reads_are_bounds_checked(){let root=fixture("memory","");let runtime=Runtime::load(&root,None,0,Default::default()).unwrap();assert!(runtime.store.data().read_bytes(&runtime.store,u32::MAX,10).is_err());assert!(runtime.store.data().read_bytes(&runtime.store,0,40*1024*1024).is_err());let _=std::fs::remove_dir_all(root);}
 #[test]fn cancelled_source_stops_before_execution(){let root=fixture("cancel","(func (export \"get_manga_list\") (param i32 i32) (result i32) i32.const 0)");let cancelled=Arc::new(AtomicBool::new(false));let mut runtime=Runtime::load(&root,None,0,cancelled.clone()).unwrap();cancelled.store(true,Ordering::Relaxed);assert!(runtime.run(&json!({"operation":"list"})).unwrap_err().to_string().contains("Cancelled"));let _=std::fs::remove_dir_all(root);}
 #[test]fn looping_source_is_interruptible_between_fuel_slices(){let root=fixture("loop","(func (export \"get_manga_list\") (param i32 i32) (result i32) (loop br 0) i32.const 0)");let cancelled=Arc::new(AtomicBool::new(false));let mut runtime=Runtime::load(&root,None,0,cancelled.clone()).unwrap();let flag=cancelled.clone();let thread=std::thread::spawn(move||{std::thread::sleep(std::time::Duration::from_millis(10));flag.store(true,Ordering::Relaxed);});let started=std::time::Instant::now();let error=runtime.run(&json!({"operation":"list"})).unwrap_err();thread.join().unwrap();assert!(error.to_string().contains("Cancelled"));assert!(started.elapsed().as_secs()<5);let _=std::fs::remove_dir_all(root);}
 #[test]fn source_package_identity_mismatch_is_not_installed(){use std::io::Write;let mut output=std::io::Cursor::new(Vec::new());{let mut zip=zip::ZipWriter::new(&mut output);zip.start_file("Payload/source.json",zip::write::SimpleFileOptions::default()).unwrap();zip.write_all(br#"{"info":{"id":"wrong.source"}}"#).unwrap();zip.finish().unwrap();}let target=std::env::temp_dir().join(format!("poyomi-install-{}",std::process::id()));let error=install(&target,&output.into_inner(),"en.test").unwrap_err();assert!(error.to_string().contains("identity"));assert!(!target.exists());}
}
