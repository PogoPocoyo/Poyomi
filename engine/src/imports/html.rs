// Adapted from the MIT-licensed aidoku-rs test runner. See vendor/source.json.
use crate::{
	FFIResult, Ptr, Rid, WasmEnv,
	libs::{HtmlDocument, HtmlElement, HtmlNode, StoreItem},
};
use scraper::Selector;
use crate::FunctionEnvMut;

enum Result {
	// Success,
	InvalidDescriptor,
	InvalidString,
	// InvalidHtml,
	InvalidQuery,
	#[allow(clippy::enum_variant_names)]
	NoResult,
	// SwiftSoupError,
}

impl From<Result> for i32 {
	fn from(result: Result) -> Self {
		match result {
			// Result::Success => 0,
			Result::InvalidDescriptor => -1,
			Result::InvalidString => -2,
			Result::InvalidQuery => -4,
			Result::NoResult => -5,
			// Result::SwiftSoupError => -6,
		}
	}
}

enum Kind {
	Unknown,
	Node,
	TextNode,
	// DataNode,
	Comment,
	Element,
	ElementList,
	Document,
}

impl From<Kind> for i32 {
	fn from(value: Kind) -> Self {
		match value {
			Kind::Unknown => 0,
			Kind::Node => 1,
			Kind::TextNode => 2,
			// Kind::DataNode => 3,
			Kind::Comment => 4,
			Kind::Element => 5,
			Kind::ElementList => 6,
			Kind::Document => 7,
		}
	}
}

pub fn parse(
	mut env: FunctionEnvMut<WasmEnv>,
	html_ptr: Ptr,
	html_len: u32,
	base_url_ptr: Ptr,
	base_url_len: u32,
) -> FFIResult {
	let Ok(text) = env.data().read_string(&env, html_ptr, html_len) else {
		return Result::InvalidString.into();
	};
	let Ok(base_url_string) = env.data().read_string(&env, base_url_ptr, base_url_len) else {
		return Result::InvalidString.into();
	};
	let document = HtmlDocument::parse(&text, Some(&base_url_string));
	env.data_mut()
		.store
		.store(StoreItem::HtmlDocument(document))
}
pub fn parse_fragment(
	mut env: FunctionEnvMut<WasmEnv>,
	html_ptr: Ptr,
	html_len: u32,
	base_url_ptr: Ptr,
	base_url_len: u32,
) -> FFIResult {
	let Ok(text) = env.data().read_string(&env, html_ptr, html_len) else {
		return Result::InvalidString.into();
	};
	let Ok(base_url_string) = env.data().read_string(&env, base_url_ptr, base_url_len) else {
		return Result::InvalidString.into();
	};
	let document = HtmlDocument::parse_fragment(&text, Some(&base_url_string));
	env.data_mut()
		.store
		.store(StoreItem::HtmlDocument(document))
}
pub fn escape(mut env: FunctionEnvMut<WasmEnv>, text_ptr: Ptr, text_len: u32) -> FFIResult {
	let Ok(text) = env.data().read_string(&env, text_ptr, text_len) else {
		return Result::InvalidString.into();
	};
	let mut escaped = String::with_capacity(text.len());
	for c in text.chars() {
		match c {
			'&' => escaped.push_str("&amp;"),
			'<' => escaped.push_str("&lt;"),
			'>' => escaped.push_str("&gt;"),
			_ => escaped.push(c),
		}
	}
	env.data_mut().store.store(StoreItem::String(escaped))
}
pub fn unescape(mut env: FunctionEnvMut<WasmEnv>, text_ptr: Ptr, text_len: u32) -> FFIResult {
	let Ok(text) = env.data().read_string(&env, text_ptr, text_len) else {
		return Result::InvalidString.into();
	};

	let mut unescaped = String::with_capacity(text.len());
	let mut chars = text.chars().peekable();

	while let Some(c) = chars.next() {
		if c == '&' {
			let mut entity = String::from("&");
			while let Some(&next_c) = chars.peek() {
				entity.push(next_c);
				if next_c == ';' || entity.len() > 10 {
					chars.next();
					break;
				}
				chars.next();
			}
			match entity.as_str() {
				"&amp;" => unescaped.push('&'),
				"&lt;" => unescaped.push('<'),
				"&gt;" => unescaped.push('>'),
				_ => unescaped.push_str(&entity),
			}
		} else {
			unescaped.push(c);
		}
	}

	env.data_mut().store.store(StoreItem::String(unescaped))
}

pub fn kind(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	fn kind_from_node(node: &HtmlNode) -> Kind {
		if node.is_element() {
			Kind::Element
		} else if node.is_comment() {
			Kind::Comment
		} else if node.is_text() {
			Kind::TextNode
		} else if node.is_document() {
			Kind::Document
		} else {
			Kind::Node
		}
	}
	match item {
		StoreItem::HtmlElement(element) => kind_from_node(&element.0),
		StoreItem::HtmlNode(node) => kind_from_node(&node),
		StoreItem::HtmlDocument(_) => Kind::Document,
		StoreItem::HtmlElementList(_) => Kind::ElementList,
		_ => Kind::Unknown,
	}
	.into()
}

pub fn child_nodes(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_node() {
		let Some(nodes) = element.child_nodes() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlNodeList(nodes))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn has_attr(mut env: FunctionEnvMut<WasmEnv>, rid: Rid, attr_ptr: Ptr, attr_len: u32) -> i32 {
	let Ok(attr) = env.data().read_string(&env, attr_ptr, attr_len) else {
		return Result::InvalidString.into();
	};
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		if element.has_attr(&attr) { 1 } else { 0 }
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn set_attr(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,kp:Ptr,kl:u32,vp:Ptr,vl:u32)->FFIResult{let(Ok(k),Ok(v))=(env.data().read_string(&env,kp,kl),env.data().read_string(&env,vp,vl))else{return -2};mutate(&mut env,rid,|html,id|set_attribute(html,id,&k,Some(&v)))}
pub fn remove_attr(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,kp:Ptr,kl:u32)->FFIResult{let Ok(k)=env.data().read_string(&env,kp,kl)else{return -2};mutate(&mut env,rid,|html,id|set_attribute(html,id,&k,None))}
pub fn set_text(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32)->FFIResult{let Ok(text)=env.data().read_string(&env,ptr,len)else{return -2};mutate(&mut env,rid,|html,id|{detach_children(html,id);if let Some(mut node)=html.tree.get_mut(id){node.append(scraper::node::Node::Text(scraper::node::Text{text:text.as_str().into()}));true}else{false}})}
pub fn set_html(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32)->FFIResult{edit_html(&mut env,rid,ptr,len,0)}
pub fn prepend(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32)->FFIResult{edit_html(&mut env,rid,ptr,len,-1)}
pub fn append(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32)->FFIResult{edit_html(&mut env,rid,ptr,len,1)}

pub fn children(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(elements) = element.children() else {
			return Result::NoResult.into();
		};
		env.data_mut()
			.store
			.store(StoreItem::HtmlElementList(elements))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn base_uri(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};

	if let Some(element) = item.as_html_element() {
		let Some(base_uri) = element.0.base_uri.as_ref() else {
			return Result::NoResult.into();
		};
		let uri = base_uri.to_string();
		env.data_mut().store.store(StoreItem::String(uri))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn own_text(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(text) = element.own_text() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::String(text))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn data(mut env:FunctionEnvMut<WasmEnv>,rid:Rid)->FFIResult{let Some(item)=env.data().store.get(rid)else{return -1};let Some((html,ids))=references(item)else{return -1};let mut text=String::new();for id in ids{if let Some(node)=html.tree.get(id){for n in node.descendants(){match n.value(){scraper::node::Node::Text(t)=>text.push_str(t),scraper::node::Node::Comment(t)=>text.push_str(t),_=>{}}}}}env.data_mut().store.store(StoreItem::String(text))}

pub fn id(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(id) = element.id() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::String(id))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn tag_name(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(tag) = element.tag_name() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::String(tag))
	} else {
		Result::InvalidDescriptor.into()
	}
}

pub fn class_name(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(class) = element.class_name() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::String(class))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn has_class(
	mut env: FunctionEnvMut<WasmEnv>,
	rid: Rid,
	class_ptr: Ptr,
	class_len: u32,
) -> i32 {
	let Ok(class) = env.data().read_string(&env, class_ptr, class_len) else {
		return Result::InvalidString.into();
	};
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		if element.has_class(&class) { 1 } else { 0 }
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn add_class(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:Ptr,len:u32)->FFIResult{edit_class(&mut env,rid,ptr,len,true)}
pub fn remove_class(mut env:FunctionEnvMut<WasmEnv>,rid:Rid,ptr:Ptr,len:u32)->FFIResult{edit_class(&mut env,rid,ptr,len,false)}

pub fn first(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(elements) = item.as_html_element_list() {
		let Some(element) = elements.0.first().cloned() else {
			return Result::InvalidDescriptor.into();
		};
		env.data_mut().store.store(StoreItem::HtmlElement(element))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn last(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(elements) = item.as_html_element_list() {
		let Some(element) = elements.0.last().cloned() else {
			return Result::InvalidDescriptor.into();
		};
		env.data_mut().store.store(StoreItem::HtmlElement(element))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn get(mut env: FunctionEnvMut<WasmEnv>, rid: Rid, index: u32) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(elements) = item.as_html_element_list() {
		let Some(element) = elements.0.get(index as usize).cloned() else {
			return Result::InvalidDescriptor.into();
		};
		env.data_mut().store.store(StoreItem::HtmlElement(element))
	} else if let StoreItem::HtmlNodeList(nodes) = item {
		let Some(node) = nodes.get(index as usize).cloned() else {
			return Result::InvalidDescriptor.into();
		};
		env.data_mut().store.store(StoreItem::HtmlNode(node))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn size(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	match item {
		StoreItem::HtmlNodeList(list) => list.len() as FFIResult,
		StoreItem::HtmlElementList(elements) => elements.0.len() as i32,
		_ => Result::InvalidDescriptor.into(),
	}
}

pub fn parent(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(parent) = element.parent() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlElement(parent))
	} else if let Some(node) = item.as_html_node() {
		let Some(parent) = node.parent() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlNode(parent))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn siblings(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(elements) = element.siblings() else {
			return Result::NoResult.into();
		};
		env.data_mut()
			.store
			.store(StoreItem::HtmlElementList(elements))
	} else if let Some(node) = item.as_html_node() {
		let Some(nodes) = node.siblings() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlNodeList(nodes))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn next(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(next_element) = element.next_sibling() else {
			return Result::NoResult.into();
		};
		env.data_mut()
			.store
			.store(StoreItem::HtmlElement(next_element))
	} else if let Some(node) = item.as_html_node() {
		let Some(next_node) = node.next_sibling() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlNode(next_node))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn previous(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(element) = item.as_html_element() {
		let Some(prev_element) = element.prev_sibling() else {
			return Result::NoResult.into();
		};
		env.data_mut()
			.store
			.store(StoreItem::HtmlElement(prev_element))
	} else if let Some(node) = item.as_html_node() {
		let Some(prev_node) = node.prev_sibling() else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlNode(prev_node))
	} else {
		Result::InvalidDescriptor.into()
	}
}

pub fn attr(mut env: FunctionEnvMut<WasmEnv>, rid: Rid, key_ptr: u32, key_len: u32) -> FFIResult {
	let Ok(key) = env.data().read_string(&env, key_ptr, key_len) else {
		return Result::InvalidString.into();
	};
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	let attr = if let Some(element) = item.as_html_element() {
		element.attr(&key)
	} else if let Some(elements) = item.as_html_element_list() {
		elements.attr(&key)
	} else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(attr) = attr {
		env.data_mut().store.store(StoreItem::String(attr))
	} else {
		Result::NoResult.into()
	}
}
pub fn outer_html(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	let attr = if let Some(element) = item.as_html_element() {
		element.outer_html()
	} else if let Some(elements) = item.as_html_element_list() {
		elements.outer_html()
	} else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(attr) = attr {
		env.data_mut().store.store(StoreItem::String(attr))
	} else {
		Result::NoResult.into()
	}
}
pub fn remove(mut env:FunctionEnvMut<WasmEnv>,rid:Rid)->FFIResult{mutate(&mut env,rid,|html,id|{if let Some(mut node)=html.tree.get_mut(id){node.detach();true}else{false}})}

pub fn select(
	mut env: FunctionEnvMut<WasmEnv>,
	rid: Rid,
	query_ptr: Ptr,
	query_len: u32,
) -> FFIResult {
	let Ok(string) = env.data().read_string(&env, query_ptr, query_len) else {
		return Result::InvalidString.into();
	};
	let Ok(selector) = Selector::parse(&string) else {
		return Result::InvalidQuery.into();
	};
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(document) = item.as_html_document() {
		let elements = document.select(&selector);
		env.data_mut()
			.store
			.store(StoreItem::HtmlElementList(elements))
	} else if let Some(element) = item.as_html_element() {
		let Some(elements) = element.select(&selector) else {
			return Result::NoResult.into();
		};
		env.data_mut()
			.store
			.store(StoreItem::HtmlElementList(elements))
	} else if let Some(elements) = item.as_html_element_list() {
		let Some(elements) = elements.select(&selector) else {
			return Result::NoResult.into();
		};
		env.data_mut()
			.store
			.store(StoreItem::HtmlElementList(elements))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn select_first(
	mut env: FunctionEnvMut<WasmEnv>,
	rid: Rid,
	query_ptr: Ptr,
	query_len: u32,
) -> FFIResult {
	let Ok(string) = env.data().read_string(&env, query_ptr, query_len) else {
		return Result::InvalidString.into();
	};
	let Ok(selector) = Selector::parse(&string) else {
		return Result::InvalidQuery.into();
	};
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(document) = item.as_html_document() {
		let Some(result) = document
			.html
			.select(&selector)
			.map(|element| {
				HtmlElement(HtmlNode {
					html: document.html.clone(),
					id: element.id(),
					base_uri: document.base_uri.clone(),
				})
			})
			.next()
		else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlElement(result))
	} else if let Some(element) = item.as_html_element() {
		let Some(result) = element.select_first(&selector) else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlElement(result))
	} else if let Some(elements) = item.as_html_element_list() {
		let Some(result) = elements.select_first(&selector) else {
			return Result::NoResult.into();
		};
		env.data_mut().store.store(StoreItem::HtmlElement(result))
	} else {
		Result::InvalidDescriptor.into()
	}
}
pub fn text(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	let text = if let Some(element) = item.as_html_element() {
		element.text(true)
	} else if let Some(node) = item.as_html_node() {
		node.text()
	} else if let Some(elements) = item.as_html_element_list() {
		elements.text(true)
	} else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(text) = text {
		env.data_mut().store.store(StoreItem::String(text))
	} else {
		Result::NoResult.into()
	}
}
pub fn untrimmed_text(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	let attr = if let Some(element) = item.as_html_element() {
		element.text(false)
	} else if let Some(elements) = item.as_html_element_list() {
		elements.text(false)
	} else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(attr) = attr {
		env.data_mut().store.store(StoreItem::String(attr))
	} else {
		Result::NoResult.into()
	}
}
pub fn html(mut env: FunctionEnvMut<WasmEnv>, rid: Rid) -> FFIResult {
	let Some(item) = env.data_mut().store.get_mut(rid) else {
		return Result::InvalidDescriptor.into();
	};
	let attr = if let Some(element) = item.as_html_element() {
		element.html()
	} else if let Some(elements) = item.as_html_element_list() {
		elements.html()
	} else {
		return Result::InvalidDescriptor.into();
	};
	if let Some(attr) = attr {
		env.data_mut().store.store(StoreItem::String(attr))
	} else {
		Result::NoResult.into()
	}
}

// Clone-on-write preserves descriptor aliases without mutating Rc<Html> unsafely.
fn references(item:&StoreItem)->Option<(std::rc::Rc<scraper::Html>,Vec<ego_tree::NodeId>)>{match item{StoreItem::HtmlDocument(d)=>Some((d.html.clone(),vec![d.html.tree.root().id()])),StoreItem::HtmlElement(e)=>Some((e.0.html.clone(),vec![e.0.id])),StoreItem::HtmlNode(e)=>Some((e.html.clone(),vec![e.id])),StoreItem::HtmlElementList(es)=>es.0.first().map(|e|(e.0.html.clone(),es.0.iter().map(|e|e.0.id).collect())),StoreItem::HtmlNodeList(es)=>es.first().map(|e|(e.html.clone(),es.iter().map(|e|e.id).collect())),_=>None}}
fn mutate(env:&mut FunctionEnvMut<WasmEnv>,rid:Rid,mut edit:impl FnMut(&mut scraper::Html,ego_tree::NodeId)->bool)->FFIResult{let Some((old,ids))=env.data().store.get(rid).and_then(references)else{return -1};let mut html=(*old).clone();for id in ids{if !edit(&mut html,id){return -1}}let new=std::rc::Rc::new(html);let node=|n:&mut HtmlNode|{if std::rc::Rc::ptr_eq(&n.html,&old){n.html=new.clone()}};for item in env.data_mut().store.storage.values_mut(){match item{StoreItem::HtmlDocument(d)=>if std::rc::Rc::ptr_eq(&d.html,&old){d.html=new.clone()},StoreItem::HtmlElement(e)=>node(&mut e.0),StoreItem::HtmlNode(n)=>node(n),StoreItem::HtmlElementList(es)=>for e in &mut es.0{node(&mut e.0)},StoreItem::HtmlNodeList(ns)=>for n in ns{node(n)},_=>{}}}0}
fn set_attribute(html:&mut scraper::Html,id:ego_tree::NodeId,key:&str,value:Option<&str>)->bool{let Some(mut node)=html.tree.get_mut(id)else{return false};let scraper::node::Node::Element(element)=node.value()else{return false};let name=element.name.clone();let mut attrs=element.attrs.iter().filter(|(name,_)|name.local.as_ref()!=key).map(|(name,value)|html5ever::Attribute{name:name.clone(),value:value.to_string().into()}).collect::<Vec<_>>();if let Some(value)=value{attrs.push(html5ever::Attribute{name:html5ever::QualName::new(None,"".into(),key.into()),value:value.into()})}*node.value()=scraper::node::Node::Element(scraper::node::Element::new(name,attrs));true}
fn detach_children(html:&mut scraper::Html,id:ego_tree::NodeId){let ids=html.tree.get(id).map(|n|n.children().map(|c|c.id()).collect::<Vec<_>>()).unwrap_or_default();for child in ids{if let Some(mut n)=html.tree.get_mut(child){n.detach()}}}
fn clone_branch(html:&mut scraper::Html,parent:ego_tree::NodeId,source:ego_tree::NodeRef<scraper::node::Node>,prepend:bool,depth:usize){if depth>256{return}let id=if prepend{html.tree.get_mut(parent).unwrap().prepend(source.value().clone()).id()}else{html.tree.get_mut(parent).unwrap().append(source.value().clone()).id()};for child in source.children(){clone_branch(html,id,child,false,depth+1)}}
fn edit_html(env:&mut FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32,position:i32)->FFIResult{let Ok(text)=env.data().read_string(&*env,ptr,len)else{return -2};let fragment=scraper::Html::parse_fragment(&text);let children=fragment.root_element().children().collect::<Vec<_>>();mutate(env,rid,|html,id|{if position==0{detach_children(html,id)}if html.tree.get(id).is_none(){return false}if position<0{for child in children.iter().rev(){clone_branch(html,id,*child,true,0)}}else{for child in &children{clone_branch(html,id,*child,false,0)}}true})}
fn edit_class(env:&mut FunctionEnvMut<WasmEnv>,rid:Rid,ptr:u32,len:u32,add:bool)->FFIResult{let Ok(value)=env.data().read_string(&*env,ptr,len)else{return -2};mutate(env,rid,|html,id|{let Some(node)=html.tree.get(id)else{return false};let Some(element)=node.value().as_element()else{return false};let current=element.attr("class").unwrap_or("");let mut names=current.split_whitespace().map(str::to_owned).collect::<Vec<_>>();for name in value.split_whitespace(){if add{if !names.iter().any(|n|n==name){names.push(name.to_owned())}}else{names.retain(|n|n!=name)}}set_attribute(html,id,"class",Some(&names.join(" ")))})}
#[cfg(test)]mod tests{
use super::*;
#[test]fn cloned_html_preserves_node_ids_and_updates_aliases(){let doc=HtmlDocument::parse("<div id='old'><b>inner</b> outside</div>",None);let selected=doc.select(&Selector::parse("div").unwrap()).0[0].clone();let mut copy=(*doc.html).clone();assert!(set_attribute(&mut copy,selected.0.id,"id",Some("new")));let changed=HtmlDocument{html:std::rc::Rc::new(copy),base_uri:None};assert_eq!(changed.select(&Selector::parse("#new").unwrap()).0.len(),1);assert_eq!(doc.select(&Selector::parse("#old").unwrap()).0.len(),1);assert_eq!(selected.own_text().unwrap(),"outside");}
}
