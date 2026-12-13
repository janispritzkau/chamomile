import ChmKit
import Foundation
import WebKit

/// Serves `chm://<book-id>/<path>` straight out of the archive.
final class ChmSchemeHandler: NSObject, WKURLSchemeHandler {
    private var active = Set<ObjectIdentifier>()
    private let queue = DispatchQueue(label: "chm.scheme", qos: .userInitiated, attributes: .concurrent)

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        active.insert(id)
        guard let url = task.request.url else { return }
        queue.async {
            let (response, data) = Self.load(url)
            DispatchQueue.main.async {
                guard self.active.remove(id) != nil else { return }
                task.didReceive(response)
                task.didReceive(data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }

    static func load(_ url: URL) -> (URLResponse, Data) {
        guard let host = url.host, var book = BookRegistry.shared.book(id: host) else {
            return notFound(url, "This help file is no longer open.")
        }
        var path = url.path
        if let link = CrossLink(path) {
            guard let other = BookRegistry.shared.sibling(named: link.fileName, of: book) else {
                return notFound(url, "“\(link.fileName)” was not found next to this file.")
            }
            book = other
            path = link.path
        }
        if path.isEmpty || path == "/" { path = book.defaultTopic ?? "/" }
        guard let data = try? book.archive.read(path) else {
            return notFound(url, "“\(path)” is not part of this help file.")
        }
        let mime = MimeType.forPath(path, data: data)
        var contentType = mime
        if mime == "text/html" {
            if ChmEncoding.declaredCharset(in: data) == nil {
                contentType += "; charset=" + (String(data: data, encoding: .ascii) == nil && String(data: data, encoding: .utf8) != nil && book.charset == "windows-1252" ? "utf-8" : book.charset)
            }
        } else if mime == "text/css" || mime == "text/javascript" {
            if !data.starts(with: [0xEF, 0xBB, 0xBF]) { contentType += "; charset=" + book.charset }
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": contentType, "Content-Length": "\(data.count)"])!
        return (response, data)
    }

    private static func notFound(_ url: URL, _ message: String) -> (URLResponse, Data) {
        let html = """
        <!doctype html><meta charset="utf-8"><title>Not found</title>
        <body style="font:14px -apple-system,system-ui;color:#666;display:flex;align-items:center;justify-content:center;height:90vh;margin:0">
        <div style="text-align:center"><div style="font-size:17px;color:#333;margin-bottom:6px">Topic not available</div>\(message
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"))</div></body>
        """
        let data = Data(html.utf8)
        let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/html; charset=utf-8"])!
        return (response, data)
    }
}

enum WebSetup {
    /// Blocks every subresource that isn't served from the archive itself.
    nonisolated(unsafe) static var ruleList: WKContentRuleList?
    nonisolated(unsafe) private static var waiting: [(WKContentRuleList) -> Void] = []

    static func compileRules() {
        let allow = ["chm", "about", "data", "blob"].map {
            #"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"ignore-previous-rules"}}"#
        }
        let rules = "[" + ([#"{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"#] + allow).joined(separator: ",") + "]"
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "chm-offline", encodedContentRuleList: rules) { list, error in
            if let error { NSLog("content rules: \(error)") }
            ruleList = list
            if let list { waiting.forEach { $0(list) } }
            waiting = []
        }
    }

    /// Calls `apply` with the compiled rules, now or once compilation finishes.
    static func withRules(_ apply: @escaping (WKContentRuleList) -> Void) {
        if let ruleList { apply(ruleList) } else { waiting.append(apply) }
    }

    /// Small compatibility layer for IE-era help pages.
    static let shim = """
    (function(){
      function add(p){ if(!p || p.attachEvent) return;
        p.attachEvent=function(n,f){ this.addEventListener(String(n).replace(/^on/i,''),f,false); return true; };
        p.detachEvent=function(n,f){ this.removeEventListener(String(n).replace(/^on/i,''),f,false); };
      }
      add(window.Element&&Element.prototype); add(window.Document&&Document.prototype); add(window.Window&&Window.prototype);
      if(!window.showModalDialog) window.showModalDialog=function(u){ location.href=u; };
      if(!window.showModelessDialog) window.showModelessDialog=function(u){ location.href=u; };
      try { if(window.HTMLElement && !('currentStyle' in HTMLElement.prototype))
        Object.defineProperty(HTMLElement.prototype,'currentStyle',{get:function(){return getComputedStyle(this);}}); } catch(e){}
      try { if(!('createStyleSheet' in document)) document.createStyleSheet=function(href){
        var el; if(href){ el=document.createElement('link'); el.rel='stylesheet'; el.href=href; } else { el=document.createElement('style'); }
        (document.head||document.documentElement).appendChild(el); return el.sheet || {}; }; } catch(e){}

      // HTML Help ActiveX control (hhctrl.ocx): turn "Related Topics" into plain links.
      function fixHH(){
        var objs=document.querySelectorAll('object');
        for(var i=0;i<objs.length;i++){
          var o=objs[i], cls=(o.getAttribute('classid')||'').toLowerCase();
          if(cls.indexOf('adb880a6')<0) continue;
          var params={}, items=[];
          var ps=o.querySelectorAll('param');
          for(var j=0;j<ps.length;j++){
            var n=(ps[j].getAttribute('name')||'').toLowerCase(), v=ps[j].getAttribute('value')||'';
            if(/^item\\d+$/.test(n)) items.push(v); else params[n]=v;
          }
          var cmd=(params.command||'').toLowerCase();
          var label=(params.button||params.text||'').replace(/^text:/i,'');
          if(cmd.indexOf('related topics')===0 && items.length){
            var box=document.createElement('span'); box.className='chm-related';
            if(label){ var b=document.createElement('b'); b.textContent=label+' '; box.appendChild(b); }
            items.forEach(function(it,k){
              var parts=it.split(';'); if(parts.length<2) return;
              var a=document.createElement('a'); a.textContent=parts[0]; a.href=parts[parts.length-1].replace(/^.*\\.chm::/i, function(m){return m;});
              if(k>0) box.appendChild(document.createTextNode(' · '));
              box.appendChild(a);
            });
            o.parentNode.replaceChild(box,o);
          } else if (o.id) {
            o.Click=function(){}; o.style.display='none';
          } else {
            o.style.display='none';
          }
        }
      }
      if(document.readyState==='loading') document.addEventListener('DOMContentLoaded',fixHH); else fixHH();

      // Pages that hide <body> until their script runs stay blank when scripts are off.
      window.addEventListener('load', function(){ setTimeout(function(){
        var b=document.body; if(b && getComputedStyle(b).visibility==='hidden') b.style.visibility='visible';
      }, 400); });
    })();
    """
}
