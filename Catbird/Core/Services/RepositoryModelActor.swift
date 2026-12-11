import Foundation
import SwiftData
import OSLog
import Petrel

/// Actor responsible for all repository-related database operations
/// This ensures thread-safe access to SwiftData models in Swift 6
@ModelActor
actor RepositoryModelActor {
    
    private let logger = Logger(subsystem: "blue.catbird", category: "RepositoryModelActor")
    
    // MARK: - Repository Record Operations
    
    /// Save a repository record to the database
    func saveRepositoryRecord(_ record: RepositoryRecord) throws {
        modelContext.insert(record)
        try modelContext.save()
        logger.info("Saved repository record: \(record.userHandle)")
    }
    
    /// Find repository record by backup ID
    func findRepositoryRecord(for backupID: UUID) throws -> RepositoryRecord? {
        let descriptor = FetchDescriptor<RepositoryRecord>(
            predicate: #Predicate { $0.backupRecordID == backupID }
        )
        return try modelContext.fetch(descriptor).first
    }
    
    /// Load all repository records
    func loadAllRepositoryRecords() throws -> [RepositoryRecord] {
        let descriptor = FetchDescriptor<RepositoryRecord>(
            sortBy: [SortDescriptor(\.parsedDate, order: .reverse)]
        )
        return try modelContext.fetch(descriptor)
    }
    
    // MARK: - Backup Record Operations
    
    /// Load all backup records
    func loadAllBackupRecords() throws -> [BackupRecord] {
        let descriptor = FetchDescriptor<BackupRecord>(
            sortBy: [SortDescriptor(\.createdDate, order: .reverse)]
        )
        return try modelContext.fetch(descriptor)
    }
    
    /// Save a backup record
    func saveBackupRecord(_ record: BackupRecord) throws {
        modelContext.insert(record)
        try modelContext.save()
        logger.info("Saved backup record: \(record.userHandle)")
    }
    
    // MARK: - Enhanced Batch Operations
    
    /// Save all parsed records in a single transaction
    func saveParsedRecords(
        repositoryRecordID: UUID,
        atProtocolRecords: [ParsedATProtocolRecord],
        posts: [ParsedPost],
        profiles: [ParsedProfile],
        connections: [ParsedConnection],
        media: [ParsedMedia],
        unknownRecords: [ParsedUnknownRecord]
    ) throws {
        logger.info("Batch saving parsed records for repository \(repositoryRecordID)")
        
        var totalRecords = 0
        
        // Insert AT Protocol records
        for record in atProtocolRecords {
            modelContext.insert(record)
            totalRecords += 1
        }
        
        // Insert posts
        for post in posts {
            modelContext.insert(post)
            totalRecords += 1
        }
        
        // Insert profiles
        for profile in profiles {
            modelContext.insert(profile)
            totalRecords += 1
        }
        
        // Insert connections
        for connection in connections {
            modelContext.insert(connection)
            totalRecords += 1
        }
        
        // Insert media
        for mediaItem in media {
            modelContext.insert(mediaItem)
            totalRecords += 1
        }
        
        // Insert unknown records
        for unknownRecord in unknownRecords {
            modelContext.insert(unknownRecord)
            totalRecords += 1
        }
        
        // Save all at once
        try modelContext.save()
        
        logger.info("Successfully saved \(totalRecords) parsed records to database")
    }
    
    /// Delete all parsed records for a repository
    func deleteAllParsedRecords(for repositoryRecordID: UUID) throws {
        logger.info("Deleting all parsed records for repository \(repositoryRecordID)")
        
        // Delete AT Protocol records
        let atProtoDescriptor = FetchDescriptor<ParsedATProtocolRecord>(
            predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
        )
        let atProtoRecords = try modelContext.fetch(atProtoDescriptor)
        for record in atProtoRecords {
            modelContext.delete(record)
        }
        
        // Delete posts
        let postDescriptor = FetchDescriptor<ParsedPost>(
            predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
        )
        let posts = try modelContext.fetch(postDescriptor)
        for post in posts {
            modelContext.delete(post)
        }
        
        // Delete profiles
        let profileDescriptor = FetchDescriptor<ParsedProfile>(
            predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
        )
        let profiles = try modelContext.fetch(profileDescriptor)
        for profile in profiles {
            modelContext.delete(profile)
        }
        
        // Delete connections
        let connectionDescriptor = FetchDescriptor<ParsedConnection>(
            predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
        )
        let connections = try modelContext.fetch(connectionDescriptor)
        for connection in connections {
            modelContext.delete(connection)
        }
        
        // Delete media
        let mediaDescriptor = FetchDescriptor<ParsedMedia>(
            predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
        )
        let mediaItems = try modelContext.fetch(mediaDescriptor)
        for mediaItem in mediaItems {
            modelContext.delete(mediaItem)
        }
        
        // Delete unknown records
        let unknownDescriptor = FetchDescriptor<ParsedUnknownRecord>(
            predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
        )
        let unknownRecords = try modelContext.fetch(unknownDescriptor)
        for unknownRecord in unknownRecords {
            modelContext.delete(unknownRecord)
        }
        
        // Save all deletions
        try modelContext.save()
        
        logger.info("Successfully deleted all parsed records for repository \(repositoryRecordID)")
    }
}
