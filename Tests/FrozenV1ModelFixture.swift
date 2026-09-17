import CoreData
import Foundation

enum FrozenV1ModelFixtureError: LocalizedError {
    case unsupportedAttributeType(String)
    case invalidDefaultValue(attribute: String, kind: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedAttributeType(let type):
            return "The frozen V1 fixture contains unsupported attribute type \(type)."
        case .invalidDefaultValue(let attribute, let kind):
            return "The frozen V1 fixture has an invalid \(kind) default for \(attribute)."
        }
    }
}

struct FrozenV1ModelFixture: Decodable {
    struct Entity: Decodable {
        var name: String
        var managedObjectClassName: String
        var constraints: [[String]]
        var attributes: [Attribute]
    }

    struct Attribute: Decodable {
        var name: String
        var type: String
        var optional: Bool
        var defaultValue: DefaultValue?
    }

    struct DefaultValue: Decodable {
        var kind: String
        var string: String?
        var integer: Int64?
        var double: Double?
        var boolean: Bool?

        func materialized(for attributeName: String) throws -> Any {
            switch kind {
            case "string":
                guard let string else {
                    throw FrozenV1ModelFixtureError.invalidDefaultValue(
                        attribute: attributeName,
                        kind: kind
                    )
                }
                return string
            case "integer":
                guard let integer else {
                    throw FrozenV1ModelFixtureError.invalidDefaultValue(
                        attribute: attributeName,
                        kind: kind
                    )
                }
                return integer
            case "double":
                guard let double else {
                    throw FrozenV1ModelFixtureError.invalidDefaultValue(
                        attribute: attributeName,
                        kind: kind
                    )
                }
                return double
            case "boolean":
                guard let boolean else {
                    throw FrozenV1ModelFixtureError.invalidDefaultValue(
                        attribute: attributeName,
                        kind: kind
                    )
                }
                return boolean
            default:
                throw FrozenV1ModelFixtureError.invalidDefaultValue(
                    attribute: attributeName,
                    kind: kind
                )
            }
        }
    }

    var versionIdentifier: String
    var entities: [Entity]

    static var sourceFileURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("TaskReminderModelV1.json")
    }

    static var fileURL: URL {
        Bundle.module.url(
            forResource: "TaskReminderModelV1",
            withExtension: "json",
            subdirectory: "Fixtures"
        ) ?? sourceFileURL
    }

    static func load() throws -> FrozenV1ModelFixture {
        try JSONDecoder().decode(
            FrozenV1ModelFixture.self,
            from: Data(contentsOf: fileURL)
        )
    }

    static func makeManagedObjectModel() throws -> NSManagedObjectModel {
        let fixture = try load()
        let model = NSManagedObjectModel()
        model.entities = try fixture.entities.map { entityFixture in
            let entity = NSEntityDescription()
            entity.name = entityFixture.name
            entity.managedObjectClassName = entityFixture.managedObjectClassName
            entity.properties = try entityFixture.attributes.map { attributeFixture in
                let attribute = NSAttributeDescription()
                attribute.name = attributeFixture.name
                attribute.attributeType = try attributeType(named: attributeFixture.type)
                attribute.isOptional = attributeFixture.optional
                attribute.defaultValue = try attributeFixture.defaultValue?.materialized(
                    for: "\(entityFixture.name).\(attributeFixture.name)"
                )
                return attribute
            }
            entity.uniquenessConstraints = entityFixture.constraints
            return entity
        }
        model.versionIdentifiers = [fixture.versionIdentifier]
        return model
    }

    private static func attributeType(named name: String) throws -> NSAttributeType {
        switch name {
        case "string": return .stringAttributeType
        case "integer64": return .integer64AttributeType
        case "double": return .doubleAttributeType
        case "binaryData": return .binaryDataAttributeType
        case "uuid": return .UUIDAttributeType
        case "date": return .dateAttributeType
        case "boolean": return .booleanAttributeType
        default: throw FrozenV1ModelFixtureError.unsupportedAttributeType(name)
        }
    }
}

struct CoreDataSchemaDescriptor: Equatable {
    struct Entity: Equatable {
        var name: String
        var managedObjectClassName: String?
        var propertyCount: Int
        var constraints: [[String]]
        var attributes: [Attribute]
    }

    struct Attribute: Equatable {
        var name: String
        var type: String
        var optional: Bool
        var defaultValue: String?
    }

    var versionIdentifiers: [String]
    var entities: [Entity]

    static func make(from model: NSManagedObjectModel) -> CoreDataSchemaDescriptor {
        CoreDataSchemaDescriptor(
            versionIdentifiers: model.versionIdentifiers
                .map { String(describing: $0) }
                .sorted(),
            entities: model.entities.map { entity in
                Entity(
                    name: entity.name ?? "<unnamed>",
                    managedObjectClassName: entity.managedObjectClassName,
                    propertyCount: entity.properties.count,
                    constraints: normalizedConstraints(entity.uniquenessConstraints),
                    attributes: entity.attributesByName.values.map { attribute in
                        Attribute(
                            name: attribute.name,
                            type: typeName(attribute.attributeType),
                            optional: attribute.isOptional,
                            defaultValue: normalizedDefaultValue(attribute)
                        )
                    }
                    .sorted { $0.name < $1.name }
                )
            }
            .sorted { $0.name < $1.name }
        )
    }

    private static func normalizedConstraints(_ constraints: [[Any]]) -> [[String]] {
        constraints.map { constraint in
            constraint.map { value in
                if let name = value as? String { return name }
                if let property = value as? NSPropertyDescription {
                    return property.name
                }
                return "<unsupported:\(String(describing: type(of: value)))>"
            }
            .sorted()
        }
        .sorted { $0.joined(separator: "\u{0}") < $1.joined(separator: "\u{0}") }
    }

    private static func typeName(_ type: NSAttributeType) -> String {
        switch type {
        case .stringAttributeType: return "string"
        case .integer64AttributeType: return "integer64"
        case .doubleAttributeType: return "double"
        case .binaryDataAttributeType: return "binaryData"
        case .UUIDAttributeType: return "uuid"
        case .dateAttributeType: return "date"
        case .booleanAttributeType: return "boolean"
        default: return "unsupported:\(type.rawValue)"
        }
    }

    private static func normalizedDefaultValue(
        _ attribute: NSAttributeDescription
    ) -> String? {
        guard let value = attribute.defaultValue else { return nil }
        switch attribute.attributeType {
        case .stringAttributeType:
            return "string:\(value as? String ?? "<invalid>")"
        case .integer64AttributeType:
            return "integer:\((value as? NSNumber)?.int64Value.description ?? "<invalid>")"
        case .doubleAttributeType:
            return "double:\((value as? NSNumber)?.doubleValue.description ?? "<invalid>")"
        case .booleanAttributeType:
            return "boolean:\((value as? NSNumber)?.boolValue.description ?? "<invalid>")"
        default:
            return "unsupported:\(String(describing: value))"
        }
    }
}
