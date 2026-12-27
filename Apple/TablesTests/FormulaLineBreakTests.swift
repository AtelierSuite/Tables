import SwiftUI
import Testing
import UIKit
@testable import Tables

@MainActor
struct FormulaLineBreakTests {
    @Test(arguments: [
        ("Tokyo Osaka", 5, 1, "Tokyo\nOsaka"),
        ("品番", 1, 0, "品\n番"),
        ("📦青", 2, 0, "📦\n青"),
        ("最後", 2, 0, "最後\n"),
        ("=B2*C2", 3, 0, "=B2*C2"),
    ])
    func breakLine(text: String, location: Int, length: Int, expected: String) throws {
        var value = text
        let input = FormulaTextField(
            text: Binding(get: { value }, set: { value = $0 }),
            isFocused: .constant(true),
            font: .systemFont(ofSize: 16),
            accessibilityIdentifier: "formulaField",
            onSubmit: {}
        )
        let coordinator = input.makeCoordinator()
        let field = ReferenceCapsuleTextField()
        field.delegate = coordinator
        field.addTarget(coordinator, action: #selector(FormulaTextField.Coordinator.textChanged(_:)), for: .editingChanged)
        field.text = text
        let start = try #require(field.position(from: field.beginningOfDocument, offset: location))
        let end = try #require(field.position(from: start, offset: length))
        field.selectedTextRange = field.textRange(from: start, to: end)
        withExtendedLifetime(coordinator) { field.breakLine() }
        #expect(value == expected)
    }
}
