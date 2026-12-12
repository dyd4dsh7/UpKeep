import Foundation

@MainActor
extension UpkeepStore {
    func canRetryOperation(_ operation: OperationID) -> Bool {
        guard !isWorking(operation) else { return false }
        switch operation {
        case let .applicationUpdate(id):
            guard let update = library.update(for: id) else { return false }
            return (update.canInstallDirectly || update.homebrewToken != nil) && !isExcluded(update)
        case let .homebrewPackage(id):
            guard let package = homebrewPackage(forID: id) else { return false }
            return package.isOutdated && !isExcluded(package)
        case let .homebrewAdoption(id): return adoptableApp(forID: id) != nil
        case let .developerPackage(id):
            guard let package = developerPackage(forID: id) else { return false }
            return package.isOutdated && package.canUpdateAutomatically && !isExcluded(package)
        case let .localModel(id):
            guard let model = localModel(forID: id) else { return false }
            return model.isOutdated && !isExcluded(model)
        default: return false
        }
    }

    func retryCompletedOperation(_ operation: OperationID) async {
        guard canRetryOperation(operation) else { return }
        switch operation {
        case let .applicationUpdate(id):
            if let update = library.update(for: id) { await performUpdate(update) }
        case let .homebrewPackage(id):
            if let package = homebrewPackage(forID: id) { await updatePackage(package) }
        case let .homebrewAdoption(id):
            if let item = adoptableApp(forID: id) { await adopt(item) }
        case let .developerPackage(id):
            if let package = developerPackage(forID: id) { await updateDeveloperPackage(package) }
        case let .localModel(id):
            if let model = localModel(forID: id) { await updateLocalModel(model) }
        default: break
        }
    }

    func canCheckOperation(_ operation: OperationID) -> Bool {
        switch operation {
        case let .applicationUpdate(id), let .homebrewAdoption(id): app(forID: id) != nil
        case let .homebrewPackage(id): homebrewPackage(forID: id) != nil
        case let .developerPackage(id): developerPackage(forID: id) != nil
        case let .localModel(id): localModel(forID: id) != nil
        default: false
        }
    }

    func checkCompletedOperation(_ operation: OperationID) async {
        guard !isWorking(operation) else { return }
        switch operation {
        case let .applicationUpdate(id), let .homebrewAdoption(id):
            if let app = app(forID: id) { await refresh(app) }
        case let .homebrewPackage(id):
            if let package = homebrewPackage(forID: id) { await refresh(package) }
        case let .developerPackage(id):
            if let package = developerPackage(forID: id) {
                await scanDeveloperPackages(manager: package.manager)
            }
        case let .localModel(id):
            if let model = localModel(forID: id) { _ = await scanLocalModels(runtime: model.runtime) }
        default: break
        }
    }
}
