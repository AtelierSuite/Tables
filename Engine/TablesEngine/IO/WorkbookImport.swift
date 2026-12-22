import Foundation

/// Opens a workbook file of any kind Tables reads besides Numbers and
/// delimited text: `.xlsx` and its templates, locked or not, `.ods` and `.xls`.
public enum WorkbookImport {
    public enum Origin: Sendable {
        case workbook
        case openDocument
        case legacyWorkbook
        case binaryWorkbook
    }

    public struct Opened: Sendable {
        public var workbook: Workbook
        public var origin: Origin
        /// The password the file was unlocked with, for locking it again on save.
        public var password: String?
    }

    public enum Failure: LocalizedError, Equatable, Sendable {
        case passwordNeeded
        case wrongPassword
        case unsupportedLock
        case tooOld
        case unreadable

        public var errorDescription: String? {
            switch self {
            case .passwordNeeded: return String(localized: "Import.Error.PasswordNeeded", bundle: .engine)
            case .wrongPassword: return String(localized: "Import.Error.WrongPassword", bundle: .engine)
            case .unsupportedLock: return String(localized: "Import.Error.UnsupportedLock", bundle: .engine)
            case .tooOld: return String(localized: "Import.Error.TooOld", bundle: .engine)
            case .unreadable: return String(localized: "Import.Error.Unreadable", bundle: .engine)
            }
        }
    }

    private static let compoundSignature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    /// Whether the file is locked with a password it has to be opened with.
    public static func isLocked(_ data: Data) -> Bool {
        data.starts(with: compoundSignature) && OfficeEncryption.isEncrypted(data)
    }

    public static func open(_ data: Data, password: String? = nil) throws -> Opened {
        guard data.starts(with: compoundSignature) else { return try package(data, password: nil) }
        guard let file = try? CompoundFile(data: data) else { throw Failure.unreadable }
        if OfficeEncryption.isEncrypted(file) {
            let inner: Data
            do {
                inner = try OfficeEncryption.package(from: file, password: password)
            } catch OfficeEncryption.Failure.passwordNeeded {
                throw Failure.passwordNeeded
            } catch OfficeEncryption.Failure.wrongPassword {
                throw Failure.wrongPassword
            } catch OfficeEncryption.Failure.unsupported {
                throw Failure.unsupportedLock
            } catch {
                throw Failure.unreadable
            }
            return try package(inner, password: password)
        }
        do {
            return Opened(workbook: try XLSReader.workbook(from: file), origin: .legacyWorkbook, password: nil)
        } catch XLSReader.Failure.encrypted {
            throw Failure.unsupportedLock
        } catch XLSReader.Failure.tooOld {
            throw Failure.tooOld
        } catch {
            throw Failure.unreadable
        }
    }

    private static func package(_ data: Data, password: String?) throws -> Opened {
        let entries = try ZipArchive.entries(in: data)
        if entries["xl/workbook.bin"] != nil {
            guard entries["xl/workbook.xml"] == nil else { throw Failure.unreadable }
            return Opened(workbook: try XLSBReader.workbook(from: entries), origin: .binaryWorkbook, password: password)
        }
        if ODSReader.isSpreadsheet(entries) {
            guard let workbook = try? ODSReader.workbook(from: entries) else { throw Failure.unreadable }
            return Opened(workbook: workbook, origin: .openDocument, password: password)
        }
        return Opened(workbook: try XLSXReader.workbook(from: entries), origin: .workbook, password: password)
    }

    /// The workbook as an `.xlsx`, locked with `password` when there is one.
    public static func data(from workbook: Workbook, macroEnabled: Bool = false, password: String?) throws -> Data {
        let package = try XLSXWriter.data(from: workbook, macroEnabled: macroEnabled)
        guard let password, !password.isEmpty else { return package }
        return try OfficeEncryption.locked(package, password: password)
    }
}
