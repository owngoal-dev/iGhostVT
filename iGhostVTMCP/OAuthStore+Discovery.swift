import Foundation

extension OAuthStore {
    // `issuer` is the server as this request reached it (`MCPRouter`):
    // the same server answers by more than one name.

    func unauthorizedResponse(issuer: String) -> HTTPResponse {
        let metadataURL = "\(issuer)/.well-known/oauth-protected-resource"
        return HTTPResponse.json(
            ["error": "invalid_token", "error_description": "Authorization required"],
            status: 401,
            extraHeaders: [
                ("WWW-Authenticate", "Bearer realm=\"ighostvt-mcp\", resource_metadata=\"\(metadataURL)\""),
            ],
        )
    }

    // MARK: - Discovery Metadata

    func protectedResourceMetadata(issuer: String) -> HTTPResponse {
        HTTPResponse.json([
            "resource": "\(issuer)/mcp",
            "authorization_servers": [issuer],
            "bearer_methods_supported": ["header"],
            "scopes_supported": ["shell"],
        ])
    }

    func authorizationServerMetadata(issuer: String) -> HTTPResponse {
        HTTPResponse.json([
            "issuer": issuer,
            "authorization_endpoint": "\(issuer)/authorize",
            "token_endpoint": "\(issuer)/token",
            "registration_endpoint": "\(issuer)/register",
            "revocation_endpoint": "\(issuer)/revoke",
            "response_types_supported": ["code"],
            "grant_types_supported": ["authorization_code", "refresh_token"],
            "code_challenge_methods_supported": ["S256"],
            "token_endpoint_auth_methods_supported": ["none"],
            "scopes_supported": ["shell"],
        ])
    }
}
