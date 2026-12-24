import Foundation

/// Shared ephemeral URLSession for API requests: no disk/memory URLCache, no cookie storage,
/// and no stale cached responses. Keeps RSS lower and avoids persisting API responses on disk.
public enum NetworkSession {
    public static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
}
