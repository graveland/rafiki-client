import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@Suite @MainActor struct SecretsTests {
    private nonisolated static let stored = Rafiki_V1_SecretDefinition.with {
        $0.name = "db"
        $0.description_p = "staging"
        $0.source = "rafiki"
        $0.version = 3
        $0.fields = [
            .with {
                $0.key = "user"
                $0.env = "PGUSER"
                $0.noScrub = true
            },
            .with {
                $0.key = "password"
                $0.env = "PGPASSWORD"
            },
        ]
        $0.hasValue_p = ["password"]
    }

    private func library(_ server: StubServer) throws -> SecretLibrary {
        try SecretLibrary(client: RafikiClient(baseURL: server.url, token: nil))
    }

    /// A daemon that holds `stored` and refuses the value of one field.
    private func server(refusing field: String = "") async throws -> StubServer {
        try await StubServer { request in
            switch request.method {
            case "ListSecretDefinitions":
                return try .unary(Rafiki_V1_ListSecretDefinitionsResponse.with { $0.rows = [Self.stored] })
            case "PutSecretDefinition":
                let ask = try request.message(Rafiki_V1_PutSecretDefinitionRequest.self)
                return try .unary(
                    Rafiki_V1_PutSecretDefinitionResponse.with { $0.definition = ask.definition })
            case "PutSecretValue":
                let ask = try request.message(Rafiki_V1_PutSecretValueRequest.self)
                if ask.field == field { return try .error(400, code: "invalid_argument") }
                return try .unary(Rafiki_V1_PutSecretValueResponse.with { $0.version = 5 })
            default: return try .unary(Rafiki_V1_DeleteSecretDefinitionResponse())
            }
        }
    }

    @Test func anEditSendsEveryFieldAndOnlyTypedValues() async throws {
        let server = try await server()
        let library = try library(server)
        await library.load()
        let form = library.form(library.rows[0])
        #expect(form.fields.map(\.hasValue) == [false, true] && !form.isNew)
        #expect(form.fields.map(\.isHidden) == [false, true])
        form.fields[0].value = "bob"
        #expect(await form.save())
        let sent = server.requests.filter { $0.method.hasPrefix("Put") }
        #expect(sent.map(\.method) == ["PutSecretDefinition", "PutSecretValue"])
        let put = try sent[0].message(Rafiki_V1_PutSecretDefinitionRequest.self).definition
        #expect(put.fields == Self.stored.fields && put.description_p == "staging")
        let value = try sent[1].message(Rafiki_V1_PutSecretValueRequest.self)
        #expect(value.name == "db" && value.field == "user" && value.value == Data("bob".utf8))
        #expect(form.fields[0].value.isEmpty && form.fields[0].hasValue)
    }

    @Test func aValueThatWasStoredIsNotKeptOrSentAgain() async throws {
        let server = try await server(refusing: "password")
        let form = try library(server).form(Self.stored)
        form.fields[0].value = "bob"
        form.fields[1].value = "long enough"
        #expect(await !form.save())
        #expect(form.error != nil && form.fields.map(\.value) == ["", "long enough"])
    }

    @Test func aChangeSomewhereElseIsNotOverwritten() async throws {
        let server = try await server()
        var old = Self.stored
        old.version = 2
        let form = try library(server).form(old)
        #expect(await !form.save())
        #expect(!server.requests.contains { $0.method.hasPrefix("Put") } && form.error != nil)
        let taken = try library(server).form()
        taken.name = "db"
        taken.fields[0].key = "a"
        taken.fields[0].env = "A"
        #expect(await !taken.save())
        #expect(taken.error == "There is already a secret named db.")
    }

    @Test func problems() async throws {
        let form = try library(try await server()).form()
        #expect(form.problem == "Give it a name.")
        form.name = "x"
        #expect(form.problem == "Add a field.")
        form.fields[0].key = "token"
        #expect(form.problem == "Each field needs a name and an environment variable.")
        form.fields[0].env = "TOKEN"
        #expect(form.problem == nil)
        form.fields[0].value = "short"
        #expect(form.problem != nil)
        form.fields[0].isHidden = false
        #expect(form.problem == nil)
        form.addField()
        #expect(form.problem == nil && form.definition.fields.count == 1)
        form.fields[1].key = "token"
        form.fields[1].env = "OTHER"
        #expect(form.problem == "Two fields have the same name.")
        form.isVault = true
        #expect(form.problem == "Give the path in Vault.")
        form.path = "kv/data/x"
        form.takesAllFields = true
        #expect(form.problem == nil && form.definition.fields.isEmpty && form.definition.allFields)
    }

    @Test func importReport() {
        #expect(SecretLibrary.text(.init()) == "Vault has nothing new.")
        let text = SecretLibrary.text(
            .with {
                $0.created = ["a", "b"]
                $0.skipped = [
                    .with {
                        $0.key = "c"
                        $0.reason = "no metadata"
                    }
                ]
            })
        #expect(text == "Added a, b.\nc: no metadata.")
    }
}
