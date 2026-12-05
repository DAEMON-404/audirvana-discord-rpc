import Foundation

/// multipart/form-data body builder (for catbox/litterbox uploads).
public enum MultipartForm {
    public static func contentType(boundary: String) -> String { "multipart/form-data; boundary=\(boundary)" }

    public static func build(boundary: String, fields: [(String, String)],
                             file: (field: String, filename: String, mime: String, data: Data)?) -> Data {
        var body = Data()
        func line(_ s: String) { body.append(Data(s.utf8)) }
        for (name, value) in fields {
            line("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        if let f = file {
            line("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(f.field)\"; filename=\"\(f.filename)\"\r\nContent-Type: \(f.mime)\r\n\r\n")
            body.append(f.data)
            line("\r\n")
        }
        line("--\(boundary)--\r\n")
        return body
    }
}

public enum UploadResponseParser {
    /// catbox / litterbox answer with the bare URL as the body.
    public static func url(from data: Data) -> String? {
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("https://"), !s.contains(" "), !s.contains("\n"), s.count < 300 else { return nil }
        return s
    }
}
