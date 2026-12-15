//
//  MBNotesFolder.h
//  Micro.blog
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MBNotesFolder : NSObject

- (instancetype) initWithChangeHandler:(void (^)(NSNumber* noteID))handler;
- (void) reconcileNotes:(NSArray *)notes;

+ (void) saveText:(NSString *)text forNoteID:(NSNumber *)noteID;
+ (void) removeFileForNoteID:(NSNumber *)noteID;
+ (nullable NSString *) textForNoteID:(NSNumber *)noteID;

@end

NS_ASSUME_NONNULL_END
