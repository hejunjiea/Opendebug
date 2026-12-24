#import <Foundation/Foundation.h>
#import "ODRescueTransactions.h"

static void Require(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static void WriteText(NSString *path, NSString *text) {
    NSError *error = nil;
    Require([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error],
            [NSString stringWithFormat:@"write %@: %@", path, error.localizedDescription]);
}

static NSString *ReadText(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        Require(argc == 4, @"expected state dir, fixture dir and jbroot");
        setenv("ODEBUG_STATE_DIR", argv[1], 1);
        NSString *fixture = @(argv[2]);
        NSString *jbroot = @(argv[3]);
        NSFileManager *manager = [NSFileManager defaultManager];
        [manager createDirectoryAtPath:fixture withIntermediateDirectories:YES attributes:nil error:NULL];
        [manager createDirectoryAtPath:[jbroot stringByAppendingString:@"/var/mobile"]
            withIntermediateDirectories:YES attributes:nil error:NULL];

        NSString *dylib = [fixture stringByAppendingPathComponent:@"Replica.dylib"];
        NSString *plist = [fixture stringByAppendingPathComponent:@"Replica.plist"];
        WriteText(dylib, @"known-good-dylib");
        WriteText(plist, @"known-good-plist");

        NSString *error = nil;
        NSDictionary *manifest = ODReplicaSnapshotPaths(@"replica", @[dylib, plist], jbroot, &error);
        Require(manifest != nil, error ?: @"snapshot failed");
        Require([manifest[@"entries"] count] == 2, @"manifest records both files");

        WriteText(dylib, @"broken-replica-dylib");
        WriteText(plist, @"broken-replica-plist");
        NSString *detail = nil;
        manifest = ODReplicaMarkActive(jbroot, &error);
        Require(manifest != nil, error ?: @"activate failed");
        Require([manifest[@"status"] isEqualToString:@"active"], @"manifest is active");
        manifest = ODReplicaQuarantine(jbroot, &detail, &error);
        Require(manifest != nil, error ?: @"quarantine failed");
        Require(![manager fileExistsAtPath:dylib], @"quarantine moves dylib");
        Require([manifest[@"status"] isEqualToString:@"quarantined"], @"manifest is quarantined");

        manifest = ODReplicaRollback(jbroot, &detail, &error);
        Require(manifest != nil, error ?: @"rollback failed");
        Require([ReadText(dylib) isEqualToString:@"known-good-dylib"], @"dylib is restored");
        Require([ReadText(plist) isEqualToString:@"known-good-plist"], @"plist is restored");
        Require([manifest[@"status"] isEqualToString:@"rolled-back"], @"manifest is rolled back");
        Require([ODReplicaStatus(jbroot)[@"status"] isEqualToString:@"rolled-back"],
                @"status reads persisted manifest");

        error = nil;
        Require(ODRescueCreatePlan(jbroot, @"quarantine", &error) == nil,
                @"quarantine plan rejects rolled-back manifest");
        error = nil;
        Require(ODReplicaMarkActive(jbroot, &error) == nil,
                @"finish rejects rolled-back manifest");
        error = nil;
        Require(ODReplicaQuarantine(jbroot, &detail, &error) == nil,
                @"direct quarantine rejects rolled-back manifest");

        NSDictionary *plan = ODRescueCreatePlan(jbroot, @"safe", &error);
        Require(plan != nil, error ?: @"safe plan creation failed");
        NSDictionary *applied = ODRescueApplyPlan(jbroot, plan[@"id"], &detail, &error);
        Require(applied != nil, error ?: @"safe plan apply failed");
        NSString *flag = [jbroot stringByAppendingString:@"/var/mobile/.eksafemode"];
        Require([manager fileExistsAtPath:flag], @"safe plan writes effective marker");
        Require(ODRescueApplyPlan(jbroot, plan[@"id"], &detail, &error) == nil,
                @"rescue plan cannot be consumed twice");

        NSDictionary *diagnosis = ODRescueDiagnose(jbroot);
        Require([diagnosis[@"format"] isEqualToString:@"odebug-rescue-diagnose-v1"],
                @"diagnosis has versioned format");
        Require([diagnosis[@"bootSessionID"] length] > 0, @"diagnosis records boot session");
    }
    puts("rescue transaction tests passed");
    return 0;
}
