import Foundation

/// The agents, models and projects T3 can start a thread with (`GET /models`).
struct ModelCatalog: Decodable, Equatable {
    struct Agent: Decodable, Hashable, Identifiable {
        let instanceId: String
        let driver: String
        let name: String
        let models: [Model]
        var id: String { instanceId }

        /// The latest models, with the given one when it is older, and the other older ones.
        func models(keeping choice: ModelChoice?) -> (first: [Model], others: [Model]) {
            let older = models.filter(\.older)
            let kept = older.filter { choice?.instanceId == id && choice?.model == $0.model }
            return (models.filter { !$0.older } + kept, older.filter { !kept.contains($0) })
        }
    }

    struct Model: Decodable, Hashable, Identifiable {
        let model: String
        let name: String
        /// A newer version of it exists.
        let older: Bool
        /// Empty when the model has no level to choose.
        let efforts: [Effort]
        let defaultEffort: String?
        var id: String { model }
    }

    struct Effort: Decodable, Hashable, Identifiable {
        let value: String
        let label: String
        var id: String { value }
    }

    struct Project: Decodable, Hashable, Identifiable {
        let id: String
        let title: String
        let defaultModel: ModelChoice?
    }

    let agents: [Agent]
    let projects: [Project]
    let defaultModel: ModelChoice?

    func agent(of choice: ModelChoice) -> Agent? {
        agents.first { $0.instanceId == choice.instanceId }
    }

    /// Nil for a model T3 no longer offers, on an old thread.
    func model(of choice: ModelChoice) -> Model? {
        agent(of: choice)?.models.first { $0.model == choice.model }
    }

    func effort(of choice: ModelChoice) -> Effort? {
        guard let model = model(of: choice) else { return nil }
        let value = choice.effort ?? model.defaultEffort
        return model.efforts.first { $0.value == value }
    }

    /// The same model of another agent does not exist, and an effort is a level of one model: the
    /// level stays only when the new model has it too.
    func choice(_ model: Model, of agent: Agent, keepingEffortOf current: ModelChoice?) -> ModelChoice {
        let effort = current?.effort.flatMap { value in model.efforts.first { $0.value == value }?.value }
        return ModelChoice(instanceId: agent.instanceId, model: model.model, effort: effort)
    }
}
