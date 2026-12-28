# Run with: ruby Tests/notes_cloud_key_test.rb
# Run the controller's save logic with synthetic records and an in-memory database.
require 'tmpdir'

def extract_methods(file, names)
	source = File.read(File.expand_path("../Source/#{file}.m", __dir__))
	found = source.scan(/^[+-] \([^\n]+\) (?:#{names.join('|')})\b[^;\n]*\n\{.*?^\}/m)
	abort "Missing #{file} methods" unless found.size == names.size
	found.join("\n")
end

source = <<~'OBJC'
	#import <CloudKit/CloudKit.h>
	#import <CommonCrypto/CommonDigest.h>
	#define RFDispatchMainAsync(block) block()
	static NSString* const kNotesSettingsType = @"Setting";
	static NSString* const kSaveKeyToCloudPrefKey = @"SaveKeyToCloud";

	@interface MBNote : NSObject
	@end
	@implementation MBNote
	__CLEAN__
	@end
	@interface MBNotesDatabase : NSObject
	@end
	@implementation MBNotesDatabase
	__DIGEST__
	@end

	@interface FakeQuery : NSObject
	@property (copy) NSArray* desiredKeys;
	@property (copy) void (^recordMatchedBlock)(CKRecordID*, CKRecord*, NSError*);
	@property (copy) void (^queryCompletionBlock)(CKQueryCursor*, NSError*);
	@end
	@implementation FakeQuery
	- (id) initWithQuery:(CKQuery *)query { return [super init]; }
	- (id) initWithCursor:(CKQueryCursor *)cursor { return [super init]; }
	@end

	@interface FakeDatabase : NSObject
	@property (strong) FakeQuery* pending;
	@property (strong) NSMutableArray* writes;
	@end
	@implementation FakeDatabase
	- (void) addOperation:(FakeQuery *)operation
	{
		NSCAssert(!self.pending && [operation.desiredKeys isEqual:@[@"notesKey"]], @"Request just the key, one page at a time");
		self.pending = operation;
	}
	- (void) saveRecord:(CKRecord *)record completionHandler:(void (^)(CKRecord*, NSError*))handler
	{
		[self.writes addObject:record];
		handler(record, nil);
	}
	- (void) reply:(NSArray *)keys more:(BOOL)more
	{
		FakeQuery* query = self.pending;
		self.pending = nil;
		NSError* failure = [NSError errorWithDomain:CKErrorDomain code:CKErrorNetworkFailure userInfo:nil];
		for (id value in keys) {
			CKRecord* record = [[CKRecord alloc] initWithRecordType:@"Setting"];
			if (value == NSNull.null) {
				query.recordMatchedBlock(record.recordID, nil, failure);
			}
			else {
				record[@"notesKey"] = value;
				query.recordMatchedBlock(record.recordID, record, nil);
			}
		}
		query.queryCompletionBlock(more ? (id)@"next" : nil, keys ? nil : failure);
	}
	@end

	#define CKQueryOperation FakeQuery
	#define CKDatabase FakeDatabase
	@interface Controller : NSObject
	@property (copy) NSString* secretKey;
	@end
	@implementation Controller
	__METHODS__
	@end

	int main(void)
	{
		@autoreleasepool {
			[NSUserDefaults.standardUserDefaults registerDefaults:@{ kSaveKeyToCloudPrefKey: @YES }];
			NSString* key = [@"ab" stringByPaddingToLength:64 withString:@"ab" startingAtIndex:0];
			NSString* other = [@"cd" stringByPaddingToLength:64 withString:@"cd" startingAtIndex:0];
			NSString* stored = [@"mkey" stringByAppendingString:key];
			Controller* controller = [Controller new];
			controller.secretKey = key;
			FakeDatabase* db = [FakeDatabase new];
			db.writes = [NSMutableArray array];
			void (^check)(void) = ^{
				[controller checkForCloudKey:key database:db cursor:nil];
			};

			check();
			[db reply:@[stored, stored] more:YES];
			NSCAssert(!db.pending && !db.writes.count, @"An existing key ends the search immediately");
			check();
			[db reply:@[other] more:YES];
			NSCAssert(db.pending && !db.writes.count, @"Follow the cursor before saving");
			[db reply:@[key.uppercaseString] more:NO];
			NSCAssert(!db.writes.count, @"A later unprefixed match prevents a duplicate");
			check();
			[db reply:nil more:NO];
			check();
			[db reply:@[NSNull.null] more:NO];
			check();
			controller.secretKey = other;
			[db reply:@[] more:NO];
			NSCAssert(!db.writes.count, @"Failed lookups and stale keys must not write");
			controller.secretKey = key;
			check();
			[NSUserDefaults.standardUserDefaults registerDefaults:@{ kSaveKeyToCloudPrefKey: @NO }];
			[db reply:@[] more:NO];
			NSCAssert(!db.writes.count, @"Disabling cloud saves during lookup must prevent a write");
			[NSUserDefaults.standardUserDefaults registerDefaults:@{ kSaveKeyToCloudPrefKey: @YES }];
			check();
			[db reply:@[other] more:YES];
			[db reply:@[] more:NO];
			CKRecord* saved = db.writes.firstObject;
			NSCAssert(db.writes.count == 1 && [saved[@"notesKey"] isEqual:stored], @"Save only the missing key");
			check();
			[db reply:@[] more:NO];
			CKRecord* concurrent = db.writes.lastObject;
			NSCAssert(db.writes.count == 2 && [concurrent.recordID isEqual:saved.recordID], @"Racing saves must target one ID");
			NSLog(@"Notes cloud key tests passed.");
		}
		return 0;
	}
OBJC

source.sub!('__CLEAN__') { extract_methods('MBNote', %w[cleanKey]) }
source.sub!('__DIGEST__') { extract_methods('MBNotesDatabase', %w[digestForText]) }
source.sub!('__METHODS__') { extract_methods('MBNotesController', %w[normalizedCloudKey checkForCloudKey saveMissingCloudKey]) }
Dir.mktmpdir('microblog-notes-cloud-') do |directory|
	path = File.join(directory, 'cloud.m')
	binary = File.join(directory, 'cloud')
	File.write(path, source)
	abort 'Compilation failed' unless system('xcrun', 'clang', '-fobjc-arc', '-framework', 'Foundation', '-framework', 'CloudKit', path, '-o', binary)
	abort 'Notes cloud key tests failed' unless system(binary)
end
