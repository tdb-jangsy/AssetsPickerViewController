//
//  AssetsManager.swift
//  Pods
//
//  Created by DragonCherry on 5/19/17.
//
//

import UIKit
import Photos

// MARK: - AssetsManagerDelegate
public protocol AssetsManagerDelegate: class {
    
    func assetsManager(manager: AssetsManager, authorizationStatusChanged oldStatus: PHAuthorizationStatus, newStatus: PHAuthorizationStatus)
    func assetsManager(manager: AssetsManager, reloadedAlbumsInSection section: Int)
    func assetsManagerFetched(manager: AssetsManager)
    
    func assetsManager(manager: AssetsManager, insertedAlbums albums: [PHAssetCollection], at indexPaths: [IndexPath])
    func assetsManager(manager: AssetsManager, removedAlbums albums: [PHAssetCollection], at indexPaths: [IndexPath])
    func assetsManager(manager: AssetsManager, updatedAlbums albums: [PHAssetCollection], at indexPaths: [IndexPath])
    
    func assetsManager(manager: AssetsManager, reloadedAlbum album: PHAssetCollection, at indexPath: IndexPath)
    func assetsManager(manager: AssetsManager, insertedAssets assets: [PHAsset], at indexPaths: [IndexPath])
    func assetsManager(manager: AssetsManager, removedAssets assets: [PHAsset], at indexPaths: [IndexPath])
    func assetsManager(manager: AssetsManager, updatedAssets assets: [PHAsset], at indexPaths: [IndexPath])
}

typealias AssetsFetchEntry = (albums: [PHFetchResult<PHAsset>], fetchMap:  [String: PHFetchResult<PHAsset>], albumMap: [String: PHAssetCollection])
typealias AssetsAlbumEntry = (fetchedAlbums: [PHAssetCollection], sortedAlbums: [PHAssetCollection], fetchResult: PHFetchResult<PHAssetCollection>)
typealias AssetsAlbumArrayEntry = (fetchedAlbumsArray: [[PHAssetCollection]], sortedAlbumsArray: [[PHAssetCollection]], albumsFetchArray: [PHFetchResult<PHAssetCollection>])

/// 백그라운드 조회 중 모으는 값. 매니저의 공유 상태에는 메인에서만 반영한다.
struct AssetsFetchState {
    var defaultAlbum: PHAssetCollection?
    var cameraRollAlbum: PHAssetCollection?
    var fetchMap = [String: PHFetchResult<PHAsset>]()
    var albumMap = [String: PHAssetCollection]()
}

// MARK: - AssetsManager
open class AssetsManager: NSObject {
    
    public static let shared = AssetsManager()
    
    open var pickerConfig = AssetsPickerConfig() {
        didSet {
            isFetchedAlbums = false
        }
    }
    
    fileprivate let imageManager = PHCachingImageManager()
    fileprivate var authorizationStatus = PHPhotoLibrary.authorizationStatus()
    var subscribers = [AssetsManagerDelegate]()
    
    fileprivate var albumMap = [String: PHAssetCollection]()
    
    var albumsFetchArray = [PHFetchResult<PHAssetCollection>]()
    var fetchMap = [String: PHFetchResult<PHAsset>]()
    
    /// stores originally fetched array
    var fetchedAlbumsArray = [[PHAssetCollection]]()
    /// stores sorted array by applying user defined comparator, it's in decreasing order by count by default, and it might same as fetchedAlbumsArray if AssetsPickerConfig has  albumFetchOptions without albumComparator
    var sortedAlbumsArray = [[PHAssetCollection]]()
    internal(set) open var fetchResult: PHFetchResult<PHAsset>?
    
    fileprivate(set) open var defaultAlbum: PHAssetCollection?
    fileprivate(set) open var cameraRollAlbum: PHAssetCollection!
    fileprivate(set) open var selectedAlbum: PHAssetCollection?
    
    fileprivate(set) var isFetchedAlbums: Bool = false
    fileprivate var resourceLoadingQueue: DispatchQueue = DispatchQueue(label: "com.assetspicker.loader", qos: .userInitiated)
    fileprivate var albumLoadingQueue: DispatchQueue = DispatchQueue(label: "com.assetspicker.album.loader", qos: .default)
    
    private override init() {
        super.init()
    }
    
    deinit { logd("Released \(type(of: self))") }
    
    open func clear() {
        
        // clear observer & subscriber
        unregisterObserver()
        unsubscribeAll()
        
        // clear cache
        if PHPhotoLibrary.authorizationStatus() == .authorized {
            imageManager.stopCachingImagesForAllAssets()
        }
        
        // clear albums
        albumMap.removeAll()
        fetchedAlbumsArray.removeAll()
        sortedAlbumsArray.removeAll()
        
        // clear assets
        fetchResult = nil
        
        // clear fetch results
        albumsFetchArray.removeAll()
        fetchMap.removeAll()
        
        // clear flags
        selectedAlbum = nil
        isFetchedAlbums = false
        
        logd("cleared AssetsManager object.")
    }
}

// MARK: - Subscriber
extension AssetsManager {
    
    open func subscribe(subscriber: AssetsManagerDelegate) {
        subscribers.append(subscriber)
    }
    
    open func unsubscribe(subscriber: AssetsManagerDelegate) {
        if let index = subscribers.firstIndex(where: { subscriber === $0 }) {
            subscribers.remove(at: index)
        }
    }

    open func unsubscribeAll() {
        subscribers.removeAll()
    }
    
    open func notifySubscribers(_ action: @escaping ((AssetsManagerDelegate) -> Void), condition: Bool = true) {
        guard condition else { return }
        // photoLibraryDidChange is now serialized onto the main queue, so this can be
        // called from the main thread — dispatching main.sync from main deadlocks.
        if Thread.isMainThread {
            for subscriber in subscribers {
                action(subscriber)
            }
        } else {
            DispatchQueue.main.sync {
                for subscriber in self.subscribers {
                    action(subscriber)
                }
            }
        }
    }
}

// MARK: - Observer
extension AssetsManager {
    open func registerObserver() {
        PHPhotoLibrary.shared().register(self)
    }
    
    open func unregisterObserver() {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }
}

// MARK: - Permission
extension AssetsManager {
    open func authorize(completion: @escaping ((Bool) -> Void)) {
        if PHPhotoLibrary.authorizationStatus() == .authorized {
            completion(true)
        } else {
            if #available(iOS 14, *) {
                PHPhotoLibrary.requestAuthorization(for: .addOnly, handler: { (status) in
                    DispatchQueue.main.async {
                        switch status {
                        case .authorized:
                            completion(true)
                        default:
                            completion(false)
                        }
                    }
                })
            } else {
                PHPhotoLibrary.requestAuthorization { (status) in
                    DispatchQueue.main.async {
                        switch status {
                        case .authorized:
                            completion(true)
                        default:
                            completion(false)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Cache
extension AssetsManager {
    
    open func cache(asset: PHAsset, size: CGSize) {
        cache(assets: [asset], size: size)
    }
    
    open func cache(assets: [PHAsset], size: CGSize) {
        imageManager.startCachingImages(for: assets, targetSize: size, contentMode: .aspectFill, options: nil)
    }
    
    open func stopCache(asset: PHAsset, size: CGSize) {
        stopCache(assets: [asset], size: size)
    }
    
    open func stopCache(assets: [PHAsset], size: CGSize) {
        imageManager.stopCachingImages(for: assets, targetSize: size, contentMode: .aspectFill, options: nil)
    }
}

// MARK: - Sources
extension AssetsManager {
    
    open var numberOfSections: Int {
        return sortedAlbumsArray.count
    }
    
    open func numberOfAlbums(inSection: Int) -> Int {
        return sortedAlbumsArray[inSection].count
    }
    
    open func numberOfAssets(at indexPath: IndexPath) -> Int {
        return Int(fetchMap[sortedAlbumsArray[indexPath.section][indexPath.row].localIdentifier]?.count ?? 0)
    }
    
    open func indexPath(forAlbum target: PHAssetCollection, inAlbumsArray albumsArray: [[PHAssetCollection]]) -> IndexPath? {
        let section = albumSection(forType: target.assetCollectionType)
        if let row = albumsArray[section].firstIndex(of: target) {
            return IndexPath(row: row, section: section)
        } else {
            return nil
        }
    }
    
    open func title(at indexPath: IndexPath) -> String? {
        return sortedAlbumsArray[indexPath.section][indexPath.row].localizedTitle
    }
    
    open func imageOfAlbum(at indexPath: IndexPath, size: CGSize, isNeedDegraded: Bool = true, completion: @escaping ((UIImage?) -> Void)) -> PHImageRequestID? {
        let album = sortedAlbumsArray[indexPath.section][indexPath.row]
        if let fetchResult = fetchMap[album.localIdentifier] {
            if let asset = pickerConfig.assetsIsScrollToBottom ? fetchResult.lastObject : fetchResult.firstObject {
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                return imageManager.requestImage(
                    for: asset,
                    targetSize: size,
                    contentMode: .aspectFill,
                    options: options,
                    resultHandler: { (image, info) in
                        let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                        if !isNeedDegraded && isDegraded {
                            return
                        }
                        DispatchQueue.main.async {
                            completion(image)
                        }
                })
            } else {
                completion(nil)
            }
        } else {
            completion(nil)
        }
        return nil
    }
    
    @discardableResult
    open func image(at index: Int, size: CGSize, isNeedDegraded: Bool = true, completion: @escaping ((UIImage?, Bool) -> Void)) -> PHImageRequestID {
        // A cell can request an image while the photo library change is shrinking
        // fetchResult — never force-unwrap or index past the current result.
        guard let fetchResult = fetchResult, index < fetchResult.count else {
            completion(nil, false)
            return PHInvalidImageRequestID
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.resizeMode = .exact
        return imageManager.requestImage(
            for: fetchResult.object(at: index),
            targetSize: size,
            contentMode: .aspectFill,
            options: options,
            resultHandler: { (image, info) in
                let isDegraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                if !isNeedDegraded && isDegraded {
                    return
                }
                DispatchQueue.main.async {
                    completion(image, isDegraded)
                }
        })
    }
    
    open func cancelRequest(requestId: PHImageRequestID) {
        imageManager.cancelImageRequest(requestId)
    }
    
    open func fetchResult(forAlbum album: PHAssetCollection) -> PHFetchResult<PHAsset>? {
        return fetchMap[album.localIdentifier]
    }
    
    open func album(at indexPath: IndexPath) -> PHAssetCollection {
        return sortedAlbumsArray[indexPath.section][indexPath.row]
    }
    
    open func albumSection(forType type: PHAssetCollectionType) -> Int {
        switch type {
        case .smartAlbum:
            return 0
        case .album:
            return 1
        case .moment:
            return 2
        @unknown default:
            fatalError()
        }
    }
    
    open func albumType(forSection section: Int) -> PHAssetCollectionType {
        switch section {
        case 0:
            return .smartAlbum
        case 1:
            return .album
        case 2:
            return .moment
        default:
            loge("Section number error: \(section)")
            return .album
        }
    }
    
    open func count(ofType type: PHAssetMediaType) -> Int {
        if let album = self.selectedAlbum, let fetchResult = fetchMap[album.localIdentifier] {
            return fetchResult.countOfAssets(with: type)
        } else {
            var count = 0
            for albums in sortedAlbumsArray {
                for album in albums {
                    if let fetchResult = fetchMap[album.localIdentifier], album.assetCollectionSubtype != .smartAlbumRecentlyAdded {
                        count += fetchResult.countOfAssets(with: type)
                    }
                }
            }
            return count
        }
    }
    
    open func isExist(asset: PHAsset) -> Bool {
        return PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).count > 0
    }
    
    @discardableResult
    open func select(album newAlbum: PHAssetCollection) -> Bool {
        if let oldAlbumIdentifier = self.selectedAlbum?.localIdentifier, oldAlbumIdentifier == newAlbum.localIdentifier {
            logi("Selected same album.")
            return false
        }
        self.selectedAlbum = newAlbum
        guard let album = AssetsManager.shared.selectedAlbum else {
            return false
        }
        guard let fetchResult = AssetsManager.shared.fetchMap[album.localIdentifier] else {
            return false
        }
        self.fetchResult = fetchResult
        return true
    }
    
    open func selectDefaultAlbum() {
        self.selectedAlbum = nil
        let allAlbums = sortedAlbumsArray.flatMap { $0 }.map { $0 }
        if let defaultAlbum = self.defaultAlbum, allAlbums.contains(defaultAlbum) {
            select(album: defaultAlbum)
        } else if let cameraRollAlbum = self.cameraRollAlbum, allAlbums.contains(cameraRollAlbum) {
            select(album: cameraRollAlbum)
        } else if let firstAlbum = allAlbums.first {
            select(album: firstAlbum)
        } else {
            logw("Cannot find fallback album!")
        }
    }
    
    open func selectAsync(album newAlbum: PHAssetCollection, completion: @escaping (Bool, PHFetchResult<PHAsset>?) -> Void) {
        if let oldAlbumIdentifier = self.selectedAlbum?.localIdentifier, oldAlbumIdentifier == newAlbum.localIdentifier {
            logi("Selected same album.")
            completion(false, nil)
        }
        self.selectedAlbum = newAlbum
        guard let album = AssetsManager.shared.selectedAlbum else { completion(false, nil)
            return
        }
        guard let fetchResult = AssetsManager.shared.fetchMap[album.localIdentifier] else { completion(false, nil)
            return
        }
        self.fetchResult = fetchResult
        completion(true, fetchResult)
    }
}

// MARK: - Model Manipulation
extension AssetsManager {
    
    func isQualified(album: PHAssetCollection) -> Bool {
        if let albumFilter = pickerConfig.albumFilter?[album.assetCollectionType], let fetchResult = fetchMap[album.localIdentifier] {
            return albumFilter(album, fetchResult)
        }
        guard self.pickerConfig.albumIsShowHiddenAlbum || album.assetCollectionSubtype != .smartAlbumAllHidden else {
            return false
        }
        guard let fetchResult = self.fetchMap[album.localIdentifier], self.pickerConfig.albumIsShowEmptyAlbum || fetchResult.count > 0 else {
            return false
        }
        return true
    }
    
    func isQualified(album: PHAssetCollection, filterBy fetchMap: [String: PHFetchResult<PHAsset>]) -> Bool {
        if let albumFilter = pickerConfig.albumFilter?[album.assetCollectionType], let fetchResult = fetchMap[album.localIdentifier] {
            return albumFilter(album, fetchResult)
        }
        guard self.pickerConfig.albumIsShowHiddenAlbum || album.assetCollectionSubtype != .smartAlbumAllHidden else {
            return false
        }
        guard let fetchResult = fetchMap[album.localIdentifier], self.pickerConfig.albumIsShowEmptyAlbum || fetchResult.count > 0 else {
            return false
        }
        return true
    }
    
    func remove(album: PHAssetCollection? = nil, indexPath: IndexPath? = nil) {
        if let indexPath = indexPath {
            fetchedAlbumsArray[indexPath.section].remove(at: indexPath.row)
        } else if let albumToRemove = album {
            for (section, fetchedAlbums) in fetchedAlbumsArray.enumerated() {
                if let row = fetchedAlbums.firstIndex(of: albumToRemove) {
                    fetchedAlbumsArray[section].remove(at: row)
                }
            }
        } else {
            logw("Empty parameters.")
        }
    }
    
    func sortedAlbums(fromAlbums albums: [PHAssetCollection]) -> [PHAssetCollection] {
        guard let albumType = albums.first?.assetCollectionType else {
            return albums
        }
        let filtered = albums.filter { self.isQualified(album: $0) }
        if let comparator = pickerConfig.albumComparator {
            return filtered.sorted(by: { (leftAlbum, rightAlbum) -> Bool in
                if let leftResult = self.fetchMap[leftAlbum.localIdentifier], let rightResult = self.fetchMap[rightAlbum.localIdentifier] {
                    return comparator(leftAlbum.assetCollectionType, (leftAlbum, leftResult), (rightAlbum, rightResult))
                } else {
                    logw("Failed to get fetch result from fetchMap. Please raise an issue if you've met this message.")
                    return true
                }
            })
        } else {
            if let _ = pickerConfig.albumFetchOptions?[albumType] {
                // return fetched album as it is
                return filtered
            } else {
                // default: by count
                return filtered.sorted(by: { Int((self.fetchMap[$0.localIdentifier]?.count) ?? 0) > Int((self.fetchMap[$1.localIdentifier]?.count) ?? 0) })
            }
        }
    }
    
    func sortedAlbums(fromAlbums albums: [PHAssetCollection], filterBy fetchMap: [String: PHFetchResult<PHAsset>]) -> [PHAssetCollection] {
        guard let albumType = albums.first?.assetCollectionType else {
            return albums
        }
        let filtered = albums.filter { self.isQualified(album: $0, filterBy: fetchMap) }
        if let comparator = pickerConfig.albumComparator {
            return filtered.sorted(by: { (leftAlbum, rightAlbum) -> Bool in
                if let leftResult = fetchMap[leftAlbum.localIdentifier], let rightResult = fetchMap[rightAlbum.localIdentifier] {
                    return comparator(leftAlbum.assetCollectionType, (leftAlbum, leftResult), (rightAlbum, rightResult))
                } else {
                    logw("Failed to get fetch result from fetchMap. Please raise an issue if you've met this message.")
                    return true
                }
            })
        } else {
            if let _ = pickerConfig.albumFetchOptions?[albumType] {
                // return fetched album as it is
                return filtered
            } else {
                // default: by count
                return filtered.sorted(by: { Int((fetchMap[$0.localIdentifier]?.count) ?? 0) > Int((fetchMap[$1.localIdentifier]?.count) ?? 0) })
            }
        }
    }
}

// MARK: - Check
extension AssetsManager {
    
    @discardableResult
    func notifyIfAuthorizationStatusChanged() -> Bool {
        var newStatus: PHAuthorizationStatus = .authorized
        if #available(iOS 14, *) {
            newStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            let oldStatus = authorizationStatus
            authorizationStatus = newStatus
            if newStatus == .limited {
                for subscriber in self.subscribers {
                    DispatchQueue.main.async { [weak self] in
                        guard let `self` = self else { return }
                        subscriber.assetsManager(manager: self, authorizationStatusChanged: oldStatus, newStatus: newStatus)
                    }
                }
                return false
            }
        } else {
            newStatus = PHPhotoLibrary.authorizationStatus()
            if authorizationStatus != newStatus {
                let oldStatus = authorizationStatus
                authorizationStatus = newStatus
                DispatchQueue.main.async { [weak self] in
                    guard let `self` = self else { return }
                    for subscriber in self.subscribers {
                        subscriber.assetsManager(manager: self, authorizationStatusChanged: oldStatus, newStatus: newStatus)
                    }
                }
            }
        }
        
        if #available(iOS 14, *) {
            return authorizationStatus == .authorized || authorizationStatus == .limited
        } else {
            return authorizationStatus == .authorized
        }
    }
    
    func isCountChanged(changeDetails: PHFetchResultChangeDetails<PHAsset>) -> Bool {
        return changeDetails.fetchResultBeforeChanges.count != changeDetails.fetchResultAfterChanges.count
    }
    
    func isThumbnailChanged(changeDetails: PHFetchResultChangeDetails<PHAsset>) -> Bool {
        
        var isChanged: Bool = false
        
        if let lastBeforeChange = changeDetails.fetchResultBeforeChanges.lastObject {
            if let lastAfterChange = changeDetails.fetchResultAfterChanges.lastObject {
                if lastBeforeChange.localIdentifier == lastAfterChange.localIdentifier {
                    if let _ = changeDetails.changedObjects.firstIndex(of: lastAfterChange) {
                        isChanged = true
                    }
                } else {
                    isChanged = true
                }
            } else {
                isChanged = true
            }
        } else {
            if let _ = changeDetails.fetchResultAfterChanges.lastObject {
                isChanged = true
            }
        }
        return isChanged
    }
}

// MARK: - Fetch
extension AssetsManager {
    
    open func fetchAlbums(isRefetch: Bool = false, completion: @escaping (([[PHAssetCollection]]) -> Void)) {
        
        if isRefetch {
            selectedAlbum = nil
            isFetchedAlbums = false
            fetchedAlbumsArray.removeAll()
            sortedAlbumsArray.removeAll()
            albumsFetchArray.removeAll()
            fetchMap.removeAll()
            albumMap.removeAll()
        }
        
        // photoLibraryDidChange(메인)가 같은 상태를 읽고 바꾸므로, 백그라운드에서는 지역 값에만 모으고 반영은 메인에서 한다
        let needsFetch = !isFetchedAlbums
        let initialState = AssetsFetchState(defaultAlbum: defaultAlbum, cameraRollAlbum: cameraRollAlbum)

        resourceLoadingQueue.async { [weak self] in
            guard let `self` = self else { return }
            var types: [PHAssetCollectionType] = [ .smartAlbum, .album ]
            if self.pickerConfig.albumIsShowMomentAlbums {
                types.append(.moment)
            }

            var fetchingState = initialState
            let entries = needsFetch ? types.map { self.fetchDefaultAlbums(forAlbumType: $0, state: &fetchingState) } : []
            let state = fetchingState

            DispatchQueue.main.async {
                if needsFetch {
                    self.defaultAlbum = state.defaultAlbum
                    self.cameraRollAlbum = state.cameraRollAlbum
                    self.fetchMap.merge(state.fetchMap) { _, new in new }
                    self.albumMap.merge(state.albumMap) { _, new in new }
                    // 덧붙이지 않고 바꿔 넣어, 조회가 겹쳐도 섹션이 늘어나지 않게 한다
                    self.fetchedAlbumsArray = entries.map { $0.fetchedAlbums }
                    self.sortedAlbumsArray = entries.map { $0.sortedAlbums }
                    self.albumsFetchArray = entries.map { $0.fetchResult }
                    self.subscribers.forEach { $0.assetsManagerFetched(manager: self) }

                    self.fetchAllAlbums(types: types) { (result) in
                        self.fetchedAlbumsArray = result.fetchedAlbumsArray
                        self.sortedAlbumsArray = result.sortedAlbumsArray
                        self.albumsFetchArray = result.albumsFetchArray

                        self.subscribers.forEach { $0.assetsManagerFetched(manager: self) }
                        self.isFetchedAlbums = true
                    }
                }
                completion(self.sortedAlbumsArray)
            }
        }
    }

    func fetchAllAlbums(types: [PHAssetCollectionType], complection: @escaping (AssetsAlbumArrayEntry) -> Void ) {

        let queue = DispatchQueue.global(qos: .userInitiated)
        let group = DispatchGroup()

        // fetchAlbumsAsync의 완료는 직렬 큐(albumLoadingQueue)에서 오므로 여기에 쓰는 것은 겹치지 않는다
        var results = [PHAssetCollectionType: (album: AssetsAlbumEntry, fetch: AssetsFetchEntry, state: AssetsFetchState)]()

        for type in types {
            queue.async(group: group) {
                group.enter()
                self.fetchAlbumsAsync(forAlbumType: type) { (albumsArrayEntry, fetchedEntry, state) in
                    results[type] = (albumsArrayEntry, fetchedEntry, state)
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            // 섹션 번호가 타입(albumSection)과 맞아야 하므로 끝난 순서가 아니라 요청한 타입 순서로 모은다
            let orderedTypes = types.filter { results[$0] != nil }
            let ordered = orderedTypes.compactMap { results[$0] }

            var state = AssetsFetchState(defaultAlbum: self.defaultAlbum, cameraRollAlbum: self.cameraRollAlbum)
            for result in ordered {
                if let defaultAlbum = result.state.defaultAlbum {
                    state.defaultAlbum = defaultAlbum
                }
                if let cameraRollAlbum = result.state.cameraRollAlbum {
                    state.cameraRollAlbum = cameraRollAlbum
                }
            }
            for (type, result) in zip(orderedTypes, ordered) {
                self.resolveDefaultAlbum(in: &state, sortedAlbums: result.album.sortedAlbums, type: type)
            }
            self.defaultAlbum = state.defaultAlbum
            self.cameraRollAlbum = state.cameraRollAlbum

            var fetchMap = [String: PHFetchResult<PHAsset>]()
            var albumMap = [String: PHAssetCollection]()
            for result in ordered {
                fetchMap.merge(result.fetch.fetchMap) { first, _ in first }
                albumMap.merge(result.fetch.albumMap) { first, _ in first }
            }
            self.fetchMap = fetchMap
            self.albumMap = albumMap

            complection((ordered.map { $0.album.fetchedAlbums }, ordered.map { $0.album.sortedAlbums }, ordered.map { $0.album.fetchResult }))
        }
    }
    
    open func fetchAssets(isRefetch: Bool = false, completion: ((PHFetchResult<PHAsset>?) -> Void)? = nil) {
        
        fetchAlbums(isRefetch: isRefetch, completion: { [weak self] _ in
            
            guard let `self` = self else { return }
            if isRefetch {
                self.fetchResult = nil
            }
            
            // set default album
            self.selectAsync(album: self.defaultAlbum ?? self.cameraRollAlbum) { successful, result in
                completion?(result)
            }
        })
        
    }
    
    /// 기본 앨범과 카메라 롤만 조회한다. 백그라운드에서 불리므로 매니저 상태 대신 `state`에만 쓴다.
    func fetchDefaultAlbums(forAlbumType type: PHAssetCollectionType, state: inout AssetsFetchState) -> AssetsAlbumEntry {

        let fetchOption = pickerConfig.albumFetchOptions?[type]
        let albumFetchResult = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: fetchOption)
        var fetchedAlbums = [PHAssetCollection]()

        let indexSet = IndexSet(integersIn: 0..<albumFetchResult.count)
        let albums = albumFetchResult.objects(at: indexSet)

        for album in albums {

            // set default album
            if album.assetCollectionSubtype == self.pickerConfig.albumDefaultType {
                state.defaultAlbum = album
                fetchAlbum(album: album, into: &state)
                fetchedAlbums.append(album)
            }
            // save alternative album
            if album.assetCollectionSubtype == .smartAlbumUserLibrary {
                state.cameraRollAlbum = album
                fetchAlbum(album: album, into: &state)
                fetchedAlbums.append(album)
            }
        }

        let sortedAlbums = self.sortedAlbums(fromAlbums: fetchedAlbums, filterBy: state.fetchMap)
        resolveDefaultAlbum(in: &state, sortedAlbums: sortedAlbums, type: type)

        return (fetchedAlbums, sortedAlbums, albumFetchResult)
    }

    private func fetchAlbum(album: PHAssetCollection, into state: inout AssetsFetchState) {
        state.fetchMap[album.localIdentifier] = PHAsset.fetchAssets(in: album, options: pickerConfig.assetFetchOptions?[album.assetCollectionType])
        state.albumMap[album.localIdentifier] = album
    }

    /// 기본 앨범을 찾지 못했으면 카메라 롤, 그것도 없으면 첫 스마트 앨범으로 정한다.
    func resolveDefaultAlbum(in state: inout AssetsFetchState, sortedAlbums: [PHAssetCollection], type: PHAssetCollectionType) {
        if let defaultAlbum = state.defaultAlbum {
            logi("Default album is \"\(defaultAlbum.localizedTitle ?? "")\"")
        } else if let cameraRollAlbum = state.cameraRollAlbum {
            state.defaultAlbum = cameraRollAlbum
            logw("Set default album with fallback default album \"\(cameraRollAlbum.localizedTitle ?? "")\"")
        } else if let firstAlbum = sortedAlbums.first, type == .smartAlbum {
            state.defaultAlbum = firstAlbum
            loge("Set default album with first item \"\(firstAlbum.localizedTitle ?? "")\"")
        } else {
            logc("Is this case could happen? Please raise an issue if you've met this message.")
        }
    }
    
    func fetchAlbums(forAlbumType type: PHAssetCollectionType) -> (fetchedAlbums: [PHAssetCollection], sortedAlbums: [PHAssetCollection], fetchResult: PHFetchResult<PHAssetCollection>) {
        
        let fetchOption = pickerConfig.albumFetchOptions?[type]
        let albumFetchResult = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: fetchOption)
        var fetchedAlbums = [PHAssetCollection]()
        
        let indexSet = IndexSet(integersIn: 0..<albumFetchResult.count)
        let albums = albumFetchResult.objects(at: indexSet)
        
        for album in albums {
            // fetch assets
            self.fetchAlbum(album: album)
            
            // set default album
            if album.assetCollectionSubtype == self.pickerConfig.albumDefaultType {
                self.defaultAlbum = album
            }
            // save alternative album
            if album.assetCollectionSubtype == .smartAlbumUserLibrary {
                self.cameraRollAlbum = album
            }
            
            fetchedAlbums.append(album)
        }
        
        // get sorted albums
        let sortedAlbums = self.sortedAlbums(fromAlbums: fetchedAlbums)
        
        // set default album
        if let defaultAlbum = self.defaultAlbum {
            logi("Default album is \"\(defaultAlbum.localizedTitle ?? "")\"")
        } else {
            if let defaultAlbum = self.defaultAlbum {
                logi("Set default album \"\(defaultAlbum.localizedTitle ?? "")\"")
            } else {
                if let cameraRollAlbum = self.cameraRollAlbum {
                    self.defaultAlbum = cameraRollAlbum
                    logw("Set default album with fallback default album \"\(cameraRollAlbum.localizedTitle ?? "")\"")
                } else {
                    if let firstAlbum = sortedAlbums.first, type == .smartAlbum {
                        self.defaultAlbum = firstAlbum
                        loge("Set default album with first item \"\(firstAlbum.localizedTitle ?? "")\"")
                    } else {
                        logc("Is this case could happen? Please raise an issue if you've met this message.")
                    }
                }
            }
        }
        
        // append album fetch result
        return (fetchedAlbums, sortedAlbums, albumFetchResult)
    }
    
    /// 한 타입의 앨범 전체를 조회한다. 백그라운드에서 불리므로 찾은 기본 앨범·카메라 롤은 매니저에 쓰지 않고 돌려준다.
    func fetchAlbumsAsync(forAlbumType type: PHAssetCollectionType, complection: @escaping (AssetsAlbumEntry, AssetsFetchEntry, AssetsFetchState) -> Void) {

        let fetchOption = pickerConfig.albumFetchOptions?[type]
        let albumFetchResult = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: fetchOption)
        var fetchedAlbums = [PHAssetCollection]()
        var state = AssetsFetchState()

        let indexSet = IndexSet(integersIn: 0..<albumFetchResult.count)
        let albums = albumFetchResult.objects(at: indexSet)

        for album in albums {

            // set default album
            if album.assetCollectionSubtype == self.pickerConfig.albumDefaultType {
                state.defaultAlbum = album
            }
            // save alternative album
            if album.assetCollectionSubtype == .smartAlbumUserLibrary {
                state.cameraRollAlbum = album
            }

            fetchedAlbums.append(album)
        }

        self.fetchAlbumAsync(albums: fetchedAlbums) { [state] entry in
            let sortedAlbums = self.sortedAlbums(fromAlbums: fetchedAlbums, filterBy: entry.fetchMap)
            complection((fetchedAlbums, sortedAlbums, albumFetchResult), entry, state)
        }
    }
    
    @discardableResult
    func fetchAlbum(album: PHAssetCollection) -> PHFetchResult<PHAsset> {
        
        let fetchResult = PHAsset.fetchAssets(in: album, options: self.pickerConfig.assetFetchOptions?[album.assetCollectionType])
        
        // cache fetch result
        self.fetchMap[album.localIdentifier] = fetchResult
        
        // cache album
        self.albumMap[album.localIdentifier] = album
        
        return fetchResult
    }
    
    func fetchAlbumAsync(albums: [PHAssetCollection], completion: @escaping (AssetsFetchEntry) -> Void) {
        
        self.albumLoadingQueue.async {
            
            var resuls: [PHFetchResult<PHAsset>] = []
            var fetchMap = [String: PHFetchResult<PHAsset>]()
            var albumMap = [String: PHAssetCollection]()
            
            for album in albums {
                let fetchResult = PHAsset.fetchAssets(in: album, options: self.pickerConfig.assetFetchOptions?[album.assetCollectionType])
                
                // cache fetch result
                fetchMap[album.localIdentifier] = fetchResult
                
                // cache album
                albumMap[album.localIdentifier] = album
                
                resuls.append(fetchResult)
            }
            
            completion((resuls, fetchMap, albumMap))
        }
    }
}

// MARK: - IndexSet Utility
extension IndexSet {
    func asArray(section: Int? = nil) -> [IndexPath] {
        var indexPaths = [IndexPath]()
        if count > 0 {
            for entry in enumerated() {
                indexPaths.append(IndexPath(row: entry.element, section: section ?? 0))
            }
        }
        return indexPaths
    }
}
