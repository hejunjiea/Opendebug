#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSDictionary *ODReplicaSnapshotPaths(NSString *name,
                                                        NSArray<NSString *> *paths,
                                                        NSString *jbroot,
                                                        NSString **error);
FOUNDATION_EXPORT NSDictionary *ODReplicaStatus(NSString *jbroot);
FOUNDATION_EXPORT NSDictionary *ODReplicaMarkActive(NSString *jbroot,
                                                     NSString **error);
FOUNDATION_EXPORT NSDictionary *ODReplicaQuarantine(NSString *jbroot,
                                                     NSString **detail,
                                                     NSString **error);
FOUNDATION_EXPORT NSDictionary *ODReplicaRollback(NSString *jbroot,
                                                   NSString **detail,
                                                   NSString **error);

FOUNDATION_EXPORT NSDictionary *ODRescueDiagnose(NSString *jbroot);
FOUNDATION_EXPORT NSDictionary *ODRescueCreatePlan(NSString *jbroot,
                                                    NSString *action,
                                                    NSString **error);
FOUNDATION_EXPORT NSDictionary *ODRescueApplyPlan(NSString *jbroot,
                                                   NSString *planID,
                                                   NSString **detail,
                                                   NSString **error);
