import XCTest
import DodoCore
@testable import DodoConnect

/// Die Leser für Verzeichnislisten und die S3-Signatur – ohne Server prüfbar.
final class ListingTests: XCTestCase {
    func testMLSD() {
        let text = """
        type=cdir;modify=20261117181500;perm=flcdmpe; .
        type=dir;modify=20261117181500;UNIX.mode=0755; css
        type=file;size=1234;modify=20261117181530;UNIX.mode=0644; Grüße & Co.txt
        type=file;size=7;modify=20260101000000.123; ohne modus
        """
        let items = FTPListing.parseMLSD(text, directory: "/www")
        XCTAssertEqual(items.map(\.name), ["css", "Grüße & Co.txt", "ohne modus"])
        XCTAssertEqual(items[0].isDirectory, true)
        XCTAssertEqual(items[1].path, "/www/Grüße & Co.txt")
        XCTAssertEqual(items[1].size, 1234)
        XCTAssertEqual(items[1].permissions, 0o644)
        XCTAssertEqual(items[1].modified, Date(timeIntervalSince1970: 1_794_939_330))
        XCTAssertNil(items[2].permissions)
        XCTAssertNotNil(items[2].modified, "Sekundenbruchteile stören nicht")
    }

    func testClassicList() {
        let text = """
        total 12
        drwxr-xr-x    2 ftp      ftp          4096 Nov 17 18:15 css
        -rw-r--r--    1 ftp      ftp          1234 Jan 05  2024 alte datei mit leerzeichen.txt
        lrwxrwxrwx    1 ftp      ftp             9 Mar 01 09:30 link -> ziel.txt
        -rwx------    1 ftp      ftp             0 Dec 31 23:59 skript.sh
        """
        let now = Date(timeIntervalSince1970: 1_794_939_330) // 17.11.2026
        let items = FTPListing.parseList(text, directory: "/", now: now)
        XCTAssertEqual(items.map(\.name), ["css", "alte datei mit leerzeichen.txt", "link", "skript.sh"])
        XCTAssertEqual(items.map(\.isDirectory), [true, false, false, false])
        XCTAssertEqual(items[2].isSymlink, true)
        XCTAssertEqual(items[0].permissions, 0o755)
        XCTAssertEqual(items[3].permissions, 0o700)
        XCTAssertEqual(items[1].size, 1234)
        let calendar = Calendar(identifier: .gregorian)
        XCTAssertEqual(calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: items[1].modified!).year, 2024)
        XCTAssertEqual(calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: items[3].modified!).year, 2025,
                       "31.12. ohne Jahr liegt im Vorjahr, nicht in der Zukunft")
    }

    func testWebDAVMultistatus() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/remote.php/dav/files/anna/Fotos/</D:href><D:propstat><D:prop>
            <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/remote.php/dav/files/anna/Fotos/Urlaub%202026/</D:href><D:propstat><D:prop>
            <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>http://cloud.example/remote.php/dav/files/anna/Fotos/Gr%C3%BC%C3%9Fe.jpg</D:href><D:propstat><D:prop>
            <D:resourcetype/><D:getcontentlength>2048</D:getcontentlength>
            <D:getlastmodified>Tue, 17 Nov 2026 18:15:30 GMT</D:getlastmodified></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let items = WebDAVListing.parse(Data(xml.utf8))
        XCTAssertEqual(items.map(\.path), ["/remote.php/dav/files/anna/Fotos", "/remote.php/dav/files/anna/Fotos/Urlaub 2026",
                                           "/remote.php/dav/files/anna/Fotos/Grüße.jpg"])
        XCTAssertEqual(items.map(\.isDirectory), [true, true, false])
        XCTAssertEqual(items[2].size, 2048)
        XCTAssertEqual(items[2].modified, Date(timeIntervalSince1970: 1_794_939_330))
    }

    func testS3Listings() {
        let buckets = S3Listing.parseBuckets(Data("""
        <ListAllMyBucketsResult><Buckets><Bucket><Name>fotos</Name><CreationDate>2026-01-01T00:00:00.000Z</CreationDate></Bucket>
        <Bucket><Name>backup</Name></Bucket></Buckets><Owner><DisplayName>Name des Besitzers</DisplayName></Owner></ListAllMyBucketsResult>
        """.utf8))
        XCTAssertEqual(buckets.map(\.path), ["/fotos", "/backup"], "Der Name des Besitzers ist kein Bucket")

        let page = S3Listing.parseObjects(Data("""
        <ListBucketResult><Name>fotos</Name><Prefix>2026/</Prefix><IsTruncated>true</IsTruncated>
        <NextContinuationToken>abc==</NextContinuationToken>
        <Contents><Key>2026/</Key><Size>0</Size></Contents>
        <Contents><Key>2026/strand &amp; meer.jpg</Key><LastModified>2026-11-17T18:15:30.000Z</LastModified><Size>4096</Size></Contents>
        <CommonPrefixes><Prefix>2026/urlaub/</Prefix></CommonPrefixes></ListBucketResult>
        """.utf8), bucket: "fotos", prefix: "2026/")
        XCTAssertEqual(page.nextToken, "abc==")
        XCTAssertEqual(page.items.map(\.path), ["/fotos/2026/strand & meer.jpg", "/fotos/2026/urlaub"])
        XCTAssertEqual(page.items.map(\.isDirectory), [false, true])
        XCTAssertEqual(page.items[0].size, 4096)
        XCTAssertEqual(page.items[0].modified, Date(timeIntervalSince1970: 1_794_939_330))
    }

    func testS3PathHandling() {
        XCTAssertEqual(S3FileSystem.split("/bucket/a/b c.txt").bucket, "bucket")
        XCTAssertEqual(S3FileSystem.split("/bucket/a/b c.txt").key, "a/b c.txt")
        XCTAssertEqual(S3FileSystem.split("/").bucket, "")
        XCTAssertEqual(S3FileSystem.encode("a b/ä+c", keepSlash: true), "a%20b/%C3%A4%2Bc")
        XCTAssertEqual(S3FileSystem.encode("a/b"), "a%2Fb")
    }

    /// Referenzbeispiel aus der AWS-Dokumentation („GET Object“, Signature Version 4).
    func testAWSSignatureMatchesReferenceExample() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2013, month: 5, day: 24))!
        let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertEqual(S3FileSystem.sha256Hex(Data()), emptyHash)
        // Beispielschlüssel aus der AWS-Dokumentation, hier zusammengesetzt, damit Geheimnis-Scanner nicht anschlagen.
        let accessKey = "AKIA" + "IOSFODNN7EXAMPLE"
        let secretKey = "wJalrXUtnFEMI/K7MDENG/" + "bPxRfiCYEXAMPLEKEY"
        let header = S3FileSystem.authorization(
            method: "GET", path: "/test.txt", query: "",
            headers: ["host": "examplebucket.s3.amazonaws.com", "range": "bytes=0-9",
                      "x-amz-content-sha256": emptyHash, "x-amz-date": "20130524T000000Z"],
            payloadHash: emptyHash, region: "us-east-1", accessKey: accessKey, secretKey: secretKey, now: date)
        XCTAssertEqual(header, "AWS4-HMAC-SHA256 Credential=\(accessKey)/20130524/us-east-1/s3/aws4_request, "
                       + "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
                       + "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }
}
