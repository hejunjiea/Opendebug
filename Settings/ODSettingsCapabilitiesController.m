#import "ODSettingsCapabilitiesController.h"

#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>

#import "ODSettingsCells.h"
#import "ODSettingsLocalization.h"
#import "ODSettingsStatus.h"

@interface ODSettingsCapabilitiesController () <UISearchResultsUpdating>
@property (nonatomic, strong) UISearchController *searchController;
@end

@implementation ODSettingsCapabilitiesController

- (instancetype)init {
    self = [super init];
    if (self) {
        self.title = ODSettingsLocalized(@"全部功能");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = ODSettingsLocalized(@"全部功能");
    self.searchController = [[UISearchController alloc]
        initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = ODSettingsLocalized(@"搜索功能名称、说明或工具名");
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self od_reloadCapabilities];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self od_buildSpecifiers];
    }
    return _specifiers;
}

- (void)od_reloadCapabilities {
    _specifiers = [self od_buildSpecifiers];
    [self reloadSpecifiers];
}

- (NSMutableArray *)od_buildSpecifiers {
    ODSettingsSummary *summary = [ODSettingsStatus currentSummaryAtDate:[NSDate date]];
    NSString *query = [self.searchController.searchBar.text
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        .lowercaseString;
    NSMutableArray *specs = [NSMutableArray array];

    for (ODSettingsGroupInfo *group in [ODSettingsStatus groups]) {
        NSMutableArray<ODSettingsCapabilityStatusInfo *> *matches = [NSMutableArray array];
        NSInteger enabledInGroup = 0;
        for (ODSettingsCapabilityStatusInfo *status in summary.states) {
            ODSettingsCapabilityInfo *capability = status.capability;
            if (![capability.groupName isEqualToString:group.name]) {
                continue;
            }
            if (status.state == ODSettingsCapabilityStateEnabled) {
                enabledInGroup++;
            }
            if (query.length > 0) {
                NSString *haystack = [@[capability.name, capability.title, capability.summary]
                    componentsJoinedByString:@"\n"].lowercaseString;
                if ([haystack rangeOfString:query].location == NSNotFound) {
                    continue;
                }
            }
            [matches addObject:status];
        }
        if (matches.count == 0) {
            continue;
        }
        NSString *header = ODSettingsLocalizedFormat(@"%@（%ld/%ld 可用）",
            group.name, (long)enabledInGroup, (long)group.capabilities.count);
        [specs addObject:[PSSpecifier groupSpecifierWithName:header]];
        for (ODSettingsCapabilityStatusInfo *status in matches) {
            ODSettingsCapabilityInfo *capability = status.capability;
            PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:@""
                                                               target:nil
                                                                  set:nil
                                                                  get:nil
                                                               detail:nil
                                                                 cell:PSListItemCell
                                                                 edit:nil];
            spec.identifier = capability.name;
            [spec setProperty:[ODSettingsCapabilityCell class] forKey:@"cellClass"];
            [spec setProperty:@(64.0) forKey:PSTableCellHeightKey];
            [spec setProperty:capability.title forKey:@"odTitle"];
            [spec setProperty:capability.summary forKey:@"odSubtitle"];
            [spec setProperty:status.stateTitle forKey:@"odStateTitle"];
            [spec setProperty:@(status.state) forKey:@"odState"];
            [specs addObject:spec];
        }
    }

    if (specs.count == 0) {
        [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"没有匹配的功能")]];
        [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"换个关键词，或清空搜索查看全部 46 项")]];
    }
    return specs;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self reloadSpecifiers];
}

@end
