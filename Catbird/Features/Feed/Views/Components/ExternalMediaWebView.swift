import SwiftUI
import WebKit

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ExternalMediaWebView: Equatable {
    let url: URL
    let htmlString: String?
    let shouldBlur: Bool
    @Binding var isLoading: Bool
    @Binding var hasError: Bool

    init(url: URL, shouldBlur: Bool, isLoading: Binding<Bool>, hasError: Binding<Bool>, htmlString: String? = nil) {
        self.url = url
        self.htmlString = htmlString
        self.shouldBlur = shouldBlur
        self._isLoading = isLoading
        self._hasError = hasError
    }

    // Add equatable conformance to prevent unnecessary recreation
    static func == (lhs: ExternalMediaWebView, rhs: ExternalMediaWebView) -> Bool {
        return lhs.url == rhs.url && lhs.shouldBlur == rhs.shouldBlur
    }
}

// MARK: - Platform-specific conformances

#if os(iOS)
/// Subclass that automatically pauses media when detached from the window (P282)
final class AutoPausingWKWebView: WKWebView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            pauseAllMediaPlayback()
        }
    }
}
extension ExternalMediaWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()

        // Configure for embedded content with better interactivity
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        // Enable user interaction
        configuration.suppressesIncrementalRendering = false

        let webView = AutoPausingWKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = UIColor.clear
        webView.scrollView.backgroundColor = UIColor.clear

        // Enable user interaction and touch events
        webView.isUserInteractionEnabled = true
        webView.scrollView.isUserInteractionEnabled = true

        // Load content once at creation
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.loadedURL = url

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
    }
    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.pauseAllMediaPlayback()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
}
#elseif os(macOS)
extension ExternalMediaWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()

        // Configure for embedded content
        // Note: Some iOS-specific properties don't exist on macOS
        configuration.suppressesIncrementalRendering = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false

        // macOS specific setup
        webView.setValue(false, forKey: "drawsBackground")
        webView.setValue(NSColor.clear, forKey: "backgroundColor")

        // Load content once at creation
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.loadedURL = url

        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        if let html = htmlString {
            webView.loadHTMLString(html, baseURL: url)
        } else {
            webView.load(URLRequest(url: url))
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
}
#endif

// MARK: - Coordinator

extension ExternalMediaWebView {
    class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let parent: ExternalMediaWebView
        var loadedURL: URL?

        init(_ parent: ExternalMediaWebView) {
            self.parent = parent
        }
        
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = true
                self.parent.hasError = false
            }
        }
        
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.hasError = false
            }
        }
        
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.hasError = true
            }
        }
        
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.hasError = true
            }
        }
        
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Allow all embed content and user interactions within the frame
            if navigationAction.targetFrame?.isMainFrame == false {
                // Always allow iframe content (embeds)
                decisionHandler(.allow)
            } else if navigationAction.navigationType == .other {
                // Allow initial load and programmatic navigation
                decisionHandler(.allow)
            } else if navigationAction.navigationType == .linkActivated {
                // Handle external link clicks by opening in Safari
                if let url = navigationAction.request.url {
                    #if os(iOS)
                    UIApplication.shared.open(url)
                    #elseif os(macOS)
                    NSWorkspace.shared.open(url)
                    #endif
                }
                decisionHandler(.cancel)
            } else {
                // Allow other types of navigation (like user interactions within embeds)
                decisionHandler(.allow)
            }
        }
        
        // Handle popup windows (some embeds need this)
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // Open popup content in Safari instead
            if let url = navigationAction.request.url {
                #if os(iOS)
                UIApplication.shared.open(url)
                #elseif os(macOS)
                NSWorkspace.shared.open(url)
                #endif
            }
            return nil
        }
    }
}

struct EmbeddedMediaWebView: View {
    let url: URL
    let embedType: ExternalMediaType
    let shouldBlur: Bool
    private let youtubeHTML: String?
    @State private var isBlurred: Bool
    @State private var isLoading = true
    @State private var hasError = false
    @State private var hasLoadedOnce = false
    @Environment(\.embedCornerRadius) private var embedCornerRadius
    
    init(url: URL, embedType: ExternalMediaType, shouldBlur: Bool) {
        self.url = url
        self.embedType = embedType
        self.shouldBlur = shouldBlur
        self._isBlurred = State(initialValue: shouldBlur)
        switch embedType {
        case .youtube(let videoId), .youtubeShorts(let videoId):
            self.youtubeHTML = Self.youtubePlayerHTML(videoId: videoId)
        default:
            self.youtubeHTML = nil
        }
    }
    
    var body: some View {
        ZStack {
            if hasError {
                errorView
            } else {
                webViewContent
                    .blur(radius: isBlurred ? 60 : 0)
                    .overlay(
                        Group {
                            if shouldBlur {
                                blurOverlay
                            }
                        }
                    )
            }
            
            if isLoading && !hasLoadedOnce {
                loadingView
            }
        }
        .frame(height: embedHeight)
        .catbirdClip(embedCornerRadius)
    }
    
    private var webViewContent: some View {
        ExternalMediaWebView(
            url: embedURL,
            shouldBlur: shouldBlur,
            isLoading: $isLoading,
            hasError: $hasError,
            htmlString: youtubeHTML
        )
        .id(embedURL.absoluteString) // Stable identity prevents recreation
        .onChange(of: isLoading) { _, newValue in
            if !newValue && !hasError {
                hasLoadedOnce = true
            }
        }
    }
    

    private static func youtubePlayerHTML(videoId: String) -> String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <style>
        *{margin:0;padding:0;box-sizing:border-box}
        html,body{width:100%;height:100%;overflow:hidden;background:#000}
        #player{position:absolute;top:0;left:0;width:100%;height:100%}
        #player iframe{width:100%!important;height:100%!important}
        </style>
        </head>
        <body>
        <div id="player"></div>
        <script src="https://www.youtube.com/iframe_api"></script>
        <script>
        function onYouTubeIframeAPIReady(){
          new YT.Player('player',{
            width:'100%',
            height:'100%',
            videoId:'\(videoId)',
            playerVars:{
              playsinline:1,
              autoplay:0,
              rel:0,
              modestbranding:1,
              origin:'https://youtube.catbird.blue'
            },
            events:{
              onError:function(e){
                var msg=document.createElement('div');
                msg.textContent='Video unavailable';
                msg.style.cssText='color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;font-family:-apple-system,sans-serif;font-size:14px';
                document.body.replaceChildren(msg);
              }
            }
          })
        }
        </script>
        </body>
        </html>
        """
    }

    private var embedURL: URL {
        switch embedType {
        case .youtube(let videoId):
            return URL(string: "https://youtube.catbird.blue?v=\(videoId)&autoplay=0&playsinline=1")!
        case .youtubeShorts(let videoId):
            return URL(string: "https://youtube.catbird.blue?v=\(videoId)&autoplay=0&playsinline=1")!
        case .vimeo(let videoId):
            return URL(string: "https://player.vimeo.com/video/\(videoId)")!
        case .twitch(let channelOrVideo):
            if channelOrVideo.contains("videos/") {
                let videoId = channelOrVideo.replacingOccurrences(of: "videos/", with: "")
                return URL(string: "https://player.twitch.tv/?video=\(videoId)&parent=catbird.app")!
            } else {
                return URL(string: "https://player.twitch.tv/?channel=\(channelOrVideo)&parent=catbird.app")!
            }
        case .spotify(let contentType, let contentId):
            return URL(string: "https://open.spotify.com/embed/\(contentType.rawValue)/\(contentId)")!
        case .appleMusic(let contentType, let contentId):
            // Apple Music uses MusicKit embeds
            return URL(string: "https://embed.music.apple.com/\(contentType.rawValue)/\(contentId)")!
        case .soundcloud(let trackUrl):
            let encodedUrl = trackUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return URL(string: "https://w.soundcloud.com/player/?url=\(encodedUrl)&auto_play=false&hide_related=true&show_comments=false&show_user=true&show_reposts=false")!
        case .giphy(let gifId):
            return URL(string: "https://giphy.com/embed/\(gifId)")!
        case .tenor(let gifId):
            return URL(string: "https://tenor.com/embed/\(gifId)")!
        case .flickr(let photoId):
            return URL(string: "https://live.staticflickr.com/embed/\(photoId)")!
        case .bandcamp(let trackOrAlbumUrl):
            let encodedUrl = trackOrAlbumUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return URL(string: "https://bandcamp.com/EmbeddedPlayer/url=\(encodedUrl)/size=large/bgcol=ffffff/linkcol=0687f5/tracklist=false/artwork=small/transparent=true/") ?? URL(string: "https://bandcamp.com/EmbeddedPlayer/url=\(encodedUrl)")!
        }
    }
    
    private var embedHeight: CGFloat {
        switch embedType {
        case .youtube, .youtubeShorts, .vimeo:
            return 200 // 16:9 aspect ratio for videos
        case .twitch:
            return 250 // Slightly taller for Twitch chat
        case .spotify, .appleMusic, .soundcloud:
            return 152 // Music player height
        case .bandcamp:
            return 120 // Bandcamp audio player height
        case .giphy, .tenor:
            return 300 // GIF display height
        case .flickr:
            return 350 // Photo display height
        }
    }
    
    @ViewBuilder
    private var blurOverlay: some View {
        if isBlurred {
            ZStack {
                Color.black.opacity(0.3)
                
                VStack(spacing: 8) {
                    Image(systemName: "eye.slash.fill")
                        .foregroundColor(.white)
                        .font(.title2)
                    
                    Text("Sensitive Content")
                        .foregroundColor(.white)
                        .font(.headline)
                    
                    Button("Show") {
                        withAnimation {
                            isBlurred = false
                        }
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, Space.lg)
                    .padding(.vertical, Space.sm)
                    .background(Color.white.opacity(0.2))
                    .catbirdClip(.sm)
                }
            }
            .onTapGesture {
                withAnimation {
                    isBlurred = false
                }
            }
        }
    }
    
    private var systemBackgroundColor: Color {
        #if os(iOS)
        return Color(platformColor: PlatformColor.platformSystemBackground)
        #elseif os(macOS)
        return Color(NSColor.windowBackgroundColor)
        #endif
    }
    
    private var loadingView: some View {
        VStack(spacing: 8) {
            ProgressView()
                .scaleEffect(0.8)
                .progressViewStyle(CircularProgressViewStyle(tint: .secondary))
            Text("Loading…")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(Space.md)
        .background(systemBackgroundColor.opacity(0.9))
        .catbirdClip(.sm)
        .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }
    
    private var errorView: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundColor(.orange)
                .font(.title2)
            
            Text("Failed to load embed")
                .font(.headline)
                .foregroundColor(.primary)
            
            Text("Tap to open in browser")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.gray.opacity(0.1))
        .onTapGesture {
            #if os(iOS)
            UIApplication.shared.open(url)
            #elseif os(macOS)
            NSWorkspace.shared.open(url)
            #endif
        }
    }
}

enum ExternalMediaType: Equatable {
    case youtube(videoId: String)
    case youtubeShorts(videoId: String)
    case vimeo(videoId: String)
    case twitch(channelOrVideo: String)
    case spotify(contentType: SpotifyContentType, contentId: String)
    case appleMusic(contentType: AppleMusicContentType, contentId: String)
    case soundcloud(trackUrl: String)
    case giphy(gifId: String)
    case tenor(gifId: String)
    case flickr(photoId: String)
    case bandcamp(url: String)
    
    var provider: ExternalMediaProvider {
        switch self {
        case .youtube: return .youtube
        case .youtubeShorts: return .youtubeShorts
        case .vimeo: return .vimeo
        case .twitch: return .twitch
        case .spotify: return .spotify
        case .appleMusic: return .appleMusic
        case .soundcloud: return .soundcloud
        case .giphy: return .giphy
        case .tenor: return .tenor
        case .flickr: return .flickr
        case .bandcamp: return .bandcamp
        }
    }
    enum SpotifyContentType: String {
        case track, album, playlist, artist, show, episode
    }
    
    enum AppleMusicContentType: String {
        case song, album, playlist, artist
    }
    
    static func detect(from url: URL) -> ExternalMediaType? {
        let host = url.host?.lowercased() ?? ""
        let path = url.path
        
        if host.contains("youtube.com") || host.contains("youtu.be") {
            if let videoId = extractYouTubeVideoId(from: url) {
                if path.contains("/shorts/") {
                    return .youtubeShorts(videoId: videoId)
                } else {
                    return .youtube(videoId: videoId)
                }
            }
        } else if host.contains("vimeo.com") {
            if let videoId = extractVimeoVideoId(from: url) {
                return .vimeo(videoId: videoId)
            }
        } else if host.contains("twitch.tv") {
            if let channelOrVideo = extractTwitchInfo(from: url) {
                return .twitch(channelOrVideo: channelOrVideo)
            }
        } else if host.contains("spotify.com") {
            if let (contentType, contentId) = extractSpotifyContent(from: url) {
                return .spotify(contentType: contentType, contentId: contentId)
            }
        } else if host.contains("music.apple.com") {
            if let (contentType, contentId) = extractAppleMusicContent(from: url) {
                return .appleMusic(contentType: contentType, contentId: contentId)
            }
        } else if host.contains("soundcloud.com") {
            return .soundcloud(trackUrl: url.absoluteString)
        } else if host.contains("giphy.com") {
            if let gifId = extractGiphyId(from: url) {
                return .giphy(gifId: gifId)
            }
        } else if host.contains("tenor.com") {
            if let gifId = extractTenorId(from: url) {
                return .tenor(gifId: gifId)
            }
        } else if host.contains("flickr.com") {
            if let photoId = extractFlickrId(from: url) {
                return .flickr(photoId: photoId)
            }
        } else if host.hasSuffix(".bandcamp.com") || host == "bandcamp.com" {
            if path.contains("/album/") || path.contains("/track/") {
                return .bandcamp(url: url.absoluteString)
            }
        }
        
        return nil
    }
    
    private static func extractYouTubeVideoId(from url: URL) -> String? {
        let urlString = url.absoluteString
        
        // Standard YouTube URL
        if let range = urlString.range(of: "v=") {
            let startIndex = range.upperBound
            let substring = urlString[startIndex...]
            let endIndex = substring.firstIndex(of: "&") ?? substring.endIndex
            return String(substring[..<endIndex])
        }
        
        // YouTube Shorts URL
        if let range = urlString.range(of: "/shorts/") {
            let startIndex = range.upperBound
            let substring = urlString[startIndex...]
            let endIndex = substring.firstIndex(of: "?") ?? substring.endIndex
            return String(substring[..<endIndex])
        }
        
        // youtu.be URL
        if url.host?.contains("youtu.be") == true {
            return String(url.path.dropFirst()) // Remove leading slash
        }
        
        return nil
    }
    
    private static func extractVimeoVideoId(from url: URL) -> String? {
        let pathComponents = url.pathComponents
        for component in pathComponents {
            if component.allSatisfy({ $0.isNumber }) && component.count > 3 {
                return component
            }
        }
        return nil
    }
    
    private static func extractTwitchInfo(from url: URL) -> String? {
        let path = url.path
        if path.contains("/videos/") {
            return path.replacingOccurrences(of: "/", with: "")
        } else {
            // Extract channel name
            let pathComponents = url.pathComponents.filter { !$0.isEmpty && $0 != "/" }
            return pathComponents.first
        }
    }
    
    private static func extractSpotifyContent(from url: URL) -> (SpotifyContentType, String)? {
        let components = url.pathComponents
        
        for (index, component) in components.enumerated() {
            if let contentType = SpotifyContentType(rawValue: component),
               index + 1 < components.count {
                let contentId = components[index + 1].split(separator: "?").first.map(String.init) ?? components[index + 1]
                return (contentType, contentId)
            }
        }
        return nil
    }
    
    private static func extractAppleMusicContent(from url: URL) -> (AppleMusicContentType, String)? {
        let components = url.pathComponents
        
        // Apple Music URLs: https://music.apple.com/us/song/song-name/id123456789
        for (index, component) in components.enumerated() {
            if let contentType = AppleMusicContentType(rawValue: component),
               index + 2 < components.count {
                let contentId = components[index + 2].replacingOccurrences(of: "id", with: "")
                return (contentType, contentId)
            }
        }
        return nil
    }
    
    private static func extractGiphyId(from url: URL) -> String? {
        let path = url.path
        
        // GIPHY URLs: https://giphy.com/gifs/gif-name-ABC123
        // or https://media.giphy.com/media/ABC123/giphy.gif
        if path.contains("/gifs/") {
            let components = path.split(separator: "/")
            return components.last?.split(separator: "-").last.map(String.init)
        } else if path.contains("/media/") {
            let components = path.split(separator: "/")
            if let mediaIndex = components.firstIndex(of: "media"),
               mediaIndex + 1 < components.count {
                return String(components[mediaIndex + 1])
            }
        }
        return nil
    }
    
    private static func extractTenorId(from url: URL) -> String? {
        let path = url.path
        
        // Tenor URLs: https://tenor.com/view/gif-name-123456789
        // or https://media.tenor.com/ABC123/video.mp4
        if path.contains("/view/") {
            let components = path.split(separator: "/")
            return components.last?.split(separator: "-").last.map(String.init)
        } else if path.contains("media.tenor.com") {
            let components = path.split(separator: "/")
            return components.first.map(String.init)
        }
        return nil
    }
    
    private static func extractFlickrId(from url: URL) -> String? {
        let path = url.path
        
        // Flickr URLs: https://www.flickr.com/photos/username/123456789/
        // or https://flic.kr/p/ABC123
        if path.contains("/photos/") {
            let components = path.split(separator: "/")
            if let photosIndex = components.firstIndex(of: "photos"),
               photosIndex + 2 < components.count {
                return String(components[photosIndex + 2])
            }
        } else if url.host?.contains("flic.kr") == true {
            let components = path.split(separator: "/")
            return components.last.map(String.init)
        }
        return nil
    }
    
    // Legacy method for compatibility
    private static func extractSpotifyTrackId(from url: URL) -> String? {
        if let (contentType, contentId) = extractSpotifyContent(from: url),
           contentType == .track {
            return contentId
        }
        return nil
    }
}
