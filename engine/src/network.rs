use crate::{WasmEnv,libs::*};use anyhow::{Result,anyhow,bail};use base64::{Engine as _,engine::general_purpose::STANDARD};use reqwest::{StatusCode,header::{HeaderMap,HeaderName,HeaderValue}};use serde_json::json;use std::sync::atomic::Ordering;
fn perform_inner(env:&mut WasmEnv,r:&NetRequest)->Result<NetResponse>{if env.cancelled.load(Ordering::Relaxed){bail!("Cancelled")};let url=r.url.as_ref().ok_or(anyhow!("URL missing"))?;if !["https","http"].contains(&url.scheme()){bail!("Unsupported URL scheme")};let wait=env.rate_next.saturating_duration_since(std::time::Instant::now());for _ in 0..(wait.as_millis()/50).min(600){if env.cancelled.load(Ordering::Relaxed){bail!("Cancelled")};std::thread::sleep(std::time::Duration::from_millis(50))}env.rate_next=std::time::Instant::now()+env.rate_interval;
 let method=match r.method{HttpMethod::Get=>"GET",HttpMethod::Post=>"POST",HttpMethod::Put=>"PUT",HttpMethod::Head=>"HEAD",HttpMethod::Delete=>"DELETE",HttpMethod::Patch=>"PATCH",HttpMethod::Options=>"OPTIONS",HttpMethod::Connect=>"CONNECT",HttpMethod::Trace=>"TRACE"};
 if env.callback.is_some(){let headers=r.headers.iter().filter_map(|(k,v)|v.to_str().ok().map(|v|(k.as_str().to_owned(),v.to_owned()))).collect::<std::collections::HashMap<_,_>>();let out=env.host(json!({"operation":"network","url":url.as_str(),"method":method,"headers":headers,"body":r.body.as_ref().map(|b|STANDARD.encode(b)),"timeout":r.timeout.unwrap_or(25.).clamp(1.,30.)}))?;if let Some(error)=out["error"].as_str(){bail!("{error}")};let mut headers=HeaderMap::new();if let Some(h)=out["headers"].as_object(){for(k,v)in h{if let (Ok(k),Some(v))=(HeaderName::from_bytes(k.as_bytes()),v.as_str()){if let Ok(v)=HeaderValue::from_str(v){headers.insert(k,v);}}}}let data=STANDARD.decode(out["data"].as_str().unwrap_or(""))?;if data.len()>32*1024*1024{bail!("Response too large")};return Ok(NetResponse{url:out["url"].as_str().unwrap_or(url.as_str()).parse()?,status:StatusCode::from_u16(out["status"].as_u64().unwrap_or(0) as u16)?,headers,data})}
 let mut builder=reqwest::blocking::Client::builder().timeout(std::time::Duration::from_secs_f64(r.timeout.unwrap_or(25.).clamp(1.,30.)));if let Ok(path)=std::env::var("CODEX_PROXY_CERT"){if let Ok(bytes)=std::fs::read(path){if let Ok(cert)=reqwest::Certificate::from_pem(&bytes){builder=builder.add_root_certificate(cert)}}}let client=builder.build()?;let mut hdrs=r.headers.clone();if let Ok(ua)=std::env::var("POYOMI_DEFAULT_UA"){if !hdrs.contains_key("user-agent"){if let Ok(v)=ua.parse(){hdrs.insert("user-agent",v);}}}let mut request=client.request(method.parse()?,url.clone()).headers(hdrs.clone());if let Some(b)=r.body.clone(){request=request.body(b)}let response=request.send()?;let url=response.url().clone();let status=response.status();let headers=response.headers().clone();use std::io::Read;let mut data=Vec::new();response.take(32*1024*1024+1).read_to_end(&mut data)?;if data.len()>32*1024*1024{bail!("Response too large")};if std::env::var("POYOMI_TRACE").is_ok(){let ct=headers.get("content-type").and_then(|v|v.to_str().ok()).unwrap_or("");let head=String::from_utf8_lossy(&data[..data.len().min(160)]).replace('\n'," ");eprintln!("[net] {} {} -> {} {} {}B req_headers={:?} body={:?}",method,url,status.as_u16(),ct,data.len(),hdrs.keys().map(|k|k.as_str()).collect::<Vec<_>>(),head);}Ok(NetResponse{url,status,headers,data})
}

/// Performs a source request and remembers the first bot-protection challenge seen during the current operation,
/// so the app can ask the user to open the site instead of showing an empty or confusing result.
pub fn perform(env:&mut WasmEnv,r:&NetRequest)->Result<NetResponse>{
 let response=perform_inner(env,r)?;
 if env.challenge.is_none()&&is_challenge(response.status.as_u16(),&response.headers,&response.data){
  env.challenge=Some(response.url.to_string());
 }
 Ok(response)
}

/// True when a response is an interstitial from Cloudflare / DDoS-Guard / a WAF rather than real content.
pub fn is_challenge(status:u16,headers:&HeaderMap,body:&[u8])->bool{
 let header=|name:&str|headers.get(name).and_then(|v|v.to_str().ok()).unwrap_or("").to_ascii_lowercase();
 if header("cf-mitigated")=="challenge"{return true}
 if !matches!(status,403|429|503){return false}
 let head=String::from_utf8_lossy(&body[..body.len().min(32*1024)]).to_ascii_lowercase();
 // WAFs that answer API calls with JSON, e.g. {"error":"captcha_required","challenge":"/@waf/challenge"}.
 if head.contains("captcha"){return true}
 if !header("content-type").contains("html"){return false}
 let server=header("server");
 if server.contains("cloudflare")||server.contains("ddos-guard"){return true}
 ["just a moment","challenge-platform","cf-browser-verification","/cdn-cgi/challenge","attention required! | cloudflare","ddos-guard","security check"].iter().any(|m|head.contains(m))
}

#[cfg(test)]mod tests{
 use super::*;
 fn headers(pairs:&[(&'static str,&'static str)])->HeaderMap{let mut h=HeaderMap::new();for(k,v)in pairs{h.insert(*k,HeaderValue::from_static(v));}h}
 #[test]fn detects_cloudflare_block_and_challenge_pages(){
  assert!(is_challenge(403,&headers(&[("content-type","text/html; charset=UTF-8"),("server","cloudflare")]),b"<!DOCTYPE html>"));
  assert!(is_challenge(503,&headers(&[("content-type","text/html")]),b"<title>Just a moment...</title>"));
  assert!(is_challenge(200,&headers(&[("cf-mitigated","challenge")]),b""));
  assert!(is_challenge(403,&headers(&[("content-type","application/json")]),br#"{"error":"captcha_required","challenge":"/@waf/challenge"}"#));
 }
 #[test]fn ignores_ordinary_errors_and_content(){
  assert!(!is_challenge(200,&headers(&[("content-type","text/html"),("server","cloudflare")]),b"<html>ok</html>"));
  assert!(!is_challenge(403,&headers(&[("content-type","application/json"),("server","cloudflare")]),b"{\"error\":\"forbidden\"}"));
  assert!(!is_challenge(404,&headers(&[("content-type","text/html")]),b"Just a moment"));
 }
}
