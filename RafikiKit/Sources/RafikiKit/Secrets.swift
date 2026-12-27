import Foundation
import Observation
import RafikiSDK

/// The secret definitions of the operator on one server. No call returns a value, so a stored one
/// can be replaced but never shown.
@MainActor @Observable
public final class SecretLibrary {
    public private(set) var rows: [Rafiki_V1_SecretDefinition] = []
    public private(set) var isLoaded = false
    public private(set) var isBusy = false
    public private(set) var error: String?
    /// What the last import did.
    public private(set) var imported: String?

    private let client: RafikiClient

    public init(client: RafikiClient) { self.client = client }

    public func load() async {
        do {
            rows = try await SecretCalls.list(client)
            isLoaded = true
            error = nil
        } catch {
            if !(error is CancellationError) { self.error = ConversationSearch.message(error) }
        }
    }

    public func form(_ row: Rafiki_V1_SecretDefinition? = nil) -> SecretForm {
        SecretForm(client: client, row: row)
    }

    public func delete(_ name: String) async {
        await run { [client] in try await SecretCalls.delete(client, name) }
    }

    /// Makes a definition for every secret in the operator's part of Vault that has none.
    public func importFromVault() async {
        imported = nil
        var answer: Rafiki_V1_ImportSecretDefinitionsResponse?
        await run { [client] in
            try await SecretCalls.importAll(client)
        } then: {
            answer = $0
        }
        if let answer { imported = Self.text(answer) }
    }

    static func text(_ answer: Rafiki_V1_ImportSecretDefinitionsResponse) -> String {
        var parts: [String] = []
        if !answer.created.isEmpty { parts.append("Added \(answer.created.joined(separator: ", ")).") }
        for skipped in answer.skipped + answer.missing { parts.append("\(skipped.key): \(skipped.reason).") }
        return parts.isEmpty ? "Vault has nothing new." : parts.joined(separator: "\n")
    }

    private func run<Answer: Sendable>(
        _ call: @Sendable () async throws -> Answer, then: (Answer) -> Void = { _ in }
    ) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            then(try await call())
            await load()
        } catch {
            if !(error is CancellationError) { self.error = ConversationSearch.message(error) }
        }
    }
}

/// One definition while it is made or edited, with the values that were typed for it.
@MainActor @Observable
public final class SecretForm: Identifiable {
    public struct Field: Identifiable, Equatable {
        public let id = UUID()
        public var key = ""
        public var env = ""
        /// Whether the value is taken out of everything an agent gets to see.
        public var isHidden = true
        /// A new value. An empty one leaves the stored value as it is.
        public var value = ""
        /// The key under which a value is stored, if one is.
        var storedKey: String?

        public var hasValue: Bool { storedKey != nil && storedKey == key }
    }

    /// A shorter value would be cut out of ordinary text everywhere.
    static let shortest = 8

    public var name: String
    public var about: String
    public var isVault: Bool
    public var path: String
    public var takesAllFields: Bool
    public var fields: [Field]
    public private(set) var isSaving = false
    public private(set) var error: String?

    public var isNew: Bool { original == nil }
    private var original: Rafiki_V1_SecretDefinition?
    private let client: RafikiClient

    init(client: RafikiClient, row: Rafiki_V1_SecretDefinition?) {
        self.client = client
        original = row
        name = row?.name ?? ""
        about = row?.description_p ?? ""
        isVault = row?.source == "vault"
        path = row?.path ?? ""
        takesAllFields = row?.allFields ?? false
        fields = row.map(Self.fields) ?? [Field()]
    }

    /// Why it cannot be saved yet, or nil.
    public var problem: String? {
        if name.isEmpty { return "Give it a name." }
        if isVault, path.isEmpty { return "Give the path in Vault." }
        if isVault, takesAllFields { return nil }
        let used = fields.filter { !Self.isBlank($0) }
        if used.isEmpty { return "Add a field." }
        if used.contains(where: { $0.key.isEmpty || $0.env.isEmpty }) {
            return "Each field needs a name and an environment variable."
        }
        if Set(used.map(\.key)).count < used.count { return "Two fields have the same name." }
        if Set(used.map(\.env)).count < used.count { return "Two fields set the same variable." }
        if let short = used.first(where: {
            !$0.value.isEmpty && $0.isHidden && $0.value.utf8.count < Self.shortest
        }) {
            return "The value of \(short.key) is too short to hide: it needs \(Self.shortest) bytes."
        }
        return nil
    }

    public func addField() { fields.append(Field()) }

    /// Stores the definition, then each value that was typed.
    public func save() async -> Bool {
        guard problem == nil, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        let typed = isVault ? [] : fields.filter { !$0.value.isEmpty }
        do {
            let current = try await SecretCalls.list(client).first { $0.name == name }
            if original == nil, current != nil {
                error = "There is already a secret named \(name)."
                return false
            }
            if let original, current?.version != original.version {
                error =
                    current == nil
                    ? "This secret was deleted. Close this and make a new one."
                    : "This secret was changed somewhere else. Close it and open it again."
                return false
            }
            let row = definition
            original = try await SecretCalls.put(client, row)
            for field in typed {
                original?.version = try await SecretCalls.set(client, name, field.key, field.value)
                // A failure further on must not send this one again.
                if let index = fields.firstIndex(where: { $0.id == field.id }) {
                    fields[index].value = ""
                    fields[index].storedKey = field.key
                }
            }
            error = nil
            return true
        } catch {
            self.error = ConversationSearch.message(error)
            return false
        }
    }

    var definition: Rafiki_V1_SecretDefinition {
        .with {
            $0.name = name
            $0.description_p = about
            $0.source = isVault ? "vault" : "rafiki"
            if isVault {
                $0.path = path
                $0.kvVersion = original?.kvVersion ?? 0
                $0.allFields = takesAllFields
            }
            if !(isVault && takesAllFields) {
                $0.fields = fields.filter { !Self.isBlank($0) }.map { field in
                    .with {
                        $0.key = field.key
                        $0.env = field.env
                        $0.noScrub = !field.isHidden
                    }
                }
            }
        }
    }

    private static func isBlank(_ field: Field) -> Bool {
        field.key.isEmpty && field.env.isEmpty && field.value.isEmpty
    }

    private static func fields(_ row: Rafiki_V1_SecretDefinition) -> [Field] {
        let fields = row.fields.map { field in
            Field(
                key: field.key, env: field.env, isHidden: !field.noScrub,
                storedKey: row.hasValue_p.contains(field.key) ? field.key : nil)
        }
        return fields.isEmpty ? [Field()] : fields
    }
}

enum SecretCalls {
    static func list(_ client: RafikiClient) async throws -> [Rafiki_V1_SecretDefinition] {
        let response: Rafiki_V1_ListSecretDefinitionsResponse = try await client.call {
            await $0.listSecretDefinitions(request: .init())
        }
        return response.rows
    }

    static func put(
        _ client: RafikiClient, _ row: Rafiki_V1_SecretDefinition
    ) async throws -> Rafiki_V1_SecretDefinition {
        let response: Rafiki_V1_PutSecretDefinitionResponse = try await client.call {
            await $0.putSecretDefinition(request: .with { $0.definition = row })
        }
        return response.definition
    }

    static func set(
        _ client: RafikiClient, _ name: String, _ field: String, _ value: String
    ) async throws -> Int64 {
        let response: Rafiki_V1_PutSecretValueResponse = try await client.call {
            await $0.putSecretValue(
                request: .with {
                    $0.name = name
                    $0.field = field
                    $0.value = Data(value.utf8)
                })
        }
        return response.version
    }

    static func delete(_ client: RafikiClient, _ name: String) async throws {
        let _: Rafiki_V1_DeleteSecretDefinitionResponse = try await client.call {
            await $0.deleteSecretDefinition(request: .with { $0.name = name })
        }
    }

    static func importAll(
        _ client: RafikiClient
    ) async throws -> Rafiki_V1_ImportSecretDefinitionsResponse {
        try await client.call { await $0.importSecretDefinitions(request: .init()) }
    }
}
