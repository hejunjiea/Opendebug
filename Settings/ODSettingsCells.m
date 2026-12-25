#import "ODSettingsCells.h"
#import "ODSettingsLocalization.h"
#import "ODSettingsStatus.h"

#import <Preferences/PSSpecifier.h>

@interface ODSettingsPillLabel : UILabel
@property (nonatomic, assign) UIEdgeInsets contentInsets;
@end

@implementation ODSettingsPillLabel

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _contentInsets = UIEdgeInsetsMake(2.0, 8.0, 2.0, 8.0);
        self.textAlignment = NSTextAlignmentCenter;
        self.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        self.clipsToBounds = YES;
        self.layer.cornerRadius = 10.0;
    }
    return self;
}

- (CGSize)intrinsicContentSize {
    CGSize size = [super intrinsicContentSize];
    return CGSizeMake(size.width + self.contentInsets.left + self.contentInsets.right,
                      size.height + self.contentInsets.top + self.contentInsets.bottom);
}

- (CGSize)sizeThatFits:(CGSize)size {
    CGSize textSize = [super sizeThatFits:size];
    return CGSizeMake(textSize.width + self.contentInsets.left + self.contentInsets.right,
                      textSize.height + self.contentInsets.top + self.contentInsets.bottom);
}

- (void)drawTextInRect:(CGRect)rect {
    [super drawTextInRect:UIEdgeInsetsInsetRect(rect, self.contentInsets)];
}

@end

static UIView *ODSettingsMakeIconBackground(UIImageView **outImageView) {
    UIView *background = [[UIView alloc] initWithFrame:CGRectZero];
    background.layer.cornerRadius = 7.0;
    background.clipsToBounds = YES;
    UIImageView *imageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    imageView.contentMode = UIViewContentModeCenter;
    imageView.tintColor = [UIColor whiteColor];
    [background addSubview:imageView];
    if (outImageView) {
        *outImageView = imageView;
    }
    return background;
}

static UIImage *ODSettingsSymbol(NSString *name) {
    UIImageConfiguration *configuration = [UIImageSymbolConfiguration
        configurationWithPointSize:15.0 weight:UIImageSymbolWeightSemibold];
    UIImage *image = [UIImage systemImageNamed:name ?: @"" withConfiguration:configuration];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIColor *ODSettingsStateColor(ODSettingsCapabilityState state) {
    switch (state) {
        case ODSettingsCapabilityStateEnabled:
            return [UIColor systemGreenColor];
        case ODSettingsCapabilityStateDisabled:
            return [UIColor systemOrangeColor];
        case ODSettingsCapabilityStateUnsupported:
        default:
            return [UIColor systemGrayColor];
    }
}

@interface ODSettingsStatusCell ()
@property (nonatomic, strong) UIView *iconBackground;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) ODSettingsPillLabel *statusPill;
@property (nonatomic, strong) NSArray<UILabel *> *metricValues;
@property (nonatomic, strong) NSArray<UILabel *> *metricCaptions;
@end

@implementation ODSettingsStatusCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        self.detailTextLabel.hidden = YES;
        UIImageView *iconView = nil;
        _iconBackground = ODSettingsMakeIconBackground(&iconView);
        _iconView = iconView;
        _iconBackground.backgroundColor = [UIColor systemBlueColor];
        _iconView.image = ODSettingsSymbol(@"wrench.and.screwdriver.fill");
        [self.contentView addSubview:_iconBackground];

        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.text = @"OpenDebug";
        [self.contentView addSubview:_nameLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        // Keep the full localized tagline visible beside the status pill.
        // English is wider than Chinese and can otherwise end in an ellipsis.
        _subtitleLabel.adjustsFontSizeToFitWidth = YES;
        _subtitleLabel.minimumScaleFactor = 0.8;
        [self.contentView addSubview:_subtitleLabel];

        _statusPill = [[ODSettingsPillLabel alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:_statusPill];

        NSMutableArray<UILabel *> *values = [NSMutableArray array];
        NSMutableArray<UILabel *> *captions = [NSMutableArray array];
        for (NSInteger index = 0; index < 3; index++) {
            UILabel *value = [[UILabel alloc] initWithFrame:CGRectZero];
            value.font = [UIFont monospacedDigitSystemFontOfSize:24.0
                                                            weight:UIFontWeightSemibold];
            value.textColor = [UIColor labelColor];
            value.textAlignment = NSTextAlignmentCenter;
            value.adjustsFontSizeToFitWidth = YES;
            value.minimumScaleFactor = 0.6;
            [self.contentView addSubview:value];
            [values addObject:value];

            UILabel *caption = [[UILabel alloc] initWithFrame:CGRectZero];
            caption.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
            caption.textColor = [UIColor secondaryLabelColor];
            caption.textAlignment = NSTextAlignmentCenter;
            // Captions have only one narrow column each. Fit localized words
            // such as "Available Features" instead of clipping them.
            caption.adjustsFontSizeToFitWidth = YES;
            caption.minimumScaleFactor = 0.7;
            [self.contentView addSubview:caption];
            [captions addObject:caption];
        }
        _metricValues = [values copy];
        _metricCaptions = [captions copy];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    id value = [specifier propertyForKey:@"odSummary"];
    if (![value isKindOfClass:[ODSettingsSummary class]]) {
        return;
    }
    ODSettingsSummary *summary = (ODSettingsSummary *)value;
    self.subtitleLabel.text = ODSettingsLocalized(@"动态调试 · 操控手机");
    self.statusPill.text = [NSString stringWithFormat:@"● %@", summary.availabilityTitle];
    UIColor *pillColor = summary.availability == ODStatusAvailabilityRunning
        ? [UIColor systemGreenColor]
        : (summary.availability == ODStatusAvailabilityNotReady
            ? [UIColor systemOrangeColor] : [UIColor systemGrayColor]);
    self.statusPill.textColor = pillColor;
    self.statusPill.backgroundColor = [pillColor colorWithAlphaComponent:0.14];

    self.metricValues[0].text = [NSString stringWithFormat:@"%ld/%ld",
                                 (long)summary.enabledCount, (long)summary.totalCount];
    self.metricCaptions[0].text = ODSettingsLocalized(@"可用功能");
    self.metricValues[1].text = summary.operatorTitle;
    self.metricCaptions[1].text = ODSettingsLocalized(@"手机操作员");
    self.metricValues[2].text = summary.connectionTitle;
    self.metricCaptions[2].text = ODSettingsLocalized(@"连接方式");
    self.accessibilityLabel = ODSettingsLocalizedFormat(
        @"OpenDebug，%@，%@，功能 %ld/%ld 可用，手机操作员%@，连接方式%@",
        summary.availabilityTitle, self.subtitleLabel.text,
        (long)summary.enabledCount, (long)summary.totalCount,
        summary.operatorTitle, summary.connectionTitle);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    self.iconBackground.frame = CGRectMake(16.0, 16.0, 44.0, 44.0);
    self.iconView.frame = self.iconBackground.bounds;

    [self.statusPill sizeToFit];
    CGSize pillSize = self.statusPill.bounds.size;
    self.statusPill.frame = CGRectMake(width - 16.0 - pillSize.width, 18.0,
                                       pillSize.width, pillSize.height);

    CGFloat titleWidth = width - 72.0 - 16.0 - pillSize.width - 8.0;
    self.nameLabel.frame = CGRectMake(72.0, 14.0, titleWidth, 24.0);
    self.subtitleLabel.frame = CGRectMake(72.0, 40.0, titleWidth, 20.0);

    CGFloat metricWidth = (width - 32.0) / 3.0;
    CGFloat metricY = 78.0;
    for (NSInteger index = 0; index < 3; index++) {
        CGFloat x = 16.0 + metricWidth * index;
        self.metricValues[index].frame = CGRectMake(x + 4.0, metricY,
                                                    metricWidth - 8.0, 28.0);
        self.metricCaptions[index].frame = CGRectMake(x + 4.0, metricY + 30.0,
                                                      metricWidth - 8.0, 16.0);
    }
    (void)height;
}

@end

@interface ODSettingsSwitchCell ()
@property (nonatomic, strong) UIView *iconBackground;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *odTitleLabel;
@property (nonatomic, strong) UILabel *odSubtitleLabel;
@property (nonatomic, strong) UISwitch *odSwitch;
@end

@implementation ODSettingsSwitchCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        self.detailTextLabel.hidden = YES;
        UIImageView *iconView = nil;
        _iconBackground = ODSettingsMakeIconBackground(&iconView);
        _iconView = iconView;
        [self.contentView addSubview:_iconBackground];
        _odTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odTitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _odTitleLabel.textColor = [UIColor labelColor];
        [self.contentView addSubview:_odTitleLabel];
        _odSubtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odSubtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _odSubtitleLabel.textColor = [UIColor secondaryLabelColor];
        _odSubtitleLabel.numberOfLines = 2;
        [self.contentView addSubview:_odSubtitleLabel];
        _odSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
        [_odSwitch addTarget:self action:@selector(od_switchChanged)
            forControlEvents:UIControlEventValueChanged];
        [self.contentView addSubview:_odSwitch];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    self.odTitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odTitle"] ?: @"");
    self.odSubtitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odSubtitle"] ?: @"");
    self.odSubtitleLabel.hidden = self.odSubtitleLabel.text.length == 0;
    self.iconView.image = ODSettingsSymbol([specifier propertyForKey:@"odIcon"]);
    UIColor *color = [specifier propertyForKey:@"odIconColor"];
    self.iconBackground.backgroundColor = [color isKindOfClass:[UIColor class]]
        ? color : [UIColor systemGrayColor];
    BOOL destructive = [[specifier propertyForKey:@"odDestructive"] boolValue];
    self.odTitleLabel.textColor = destructive ? [UIColor systemRedColor] : [UIColor labelColor];
    BOOL value = NO;
    id valueBlock = [specifier propertyForKey:@"odValue"];
    if (valueBlock) {
        BOOL (^getter)(void) = valueBlock;
        value = getter();
    } else {
        value = [[specifier propertyForKey:@"odSwitchOn"] boolValue];
    }
    self.odSwitch.on = value;
    self.odSwitch.accessibilityLabel = ODSettingsLocalizedFormat(@"%@，%@",
        self.odTitleLabel.text, value ? ODSettingsLocalized(@"已开启") : ODSettingsLocalized(@"已关闭"));
}

- (void)od_switchChanged {
    UIImpactFeedbackGenerator *feedback =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    id block = [self.specifier propertyForKey:@"odOnToggle"];
    if (block) {
        void (^toggle)(BOOL) = block;
        toggle(self.odSwitch.isOn);
    }
    self.odSwitch.accessibilityLabel = ODSettingsLocalizedFormat(@"%@，%@",
        self.odTitleLabel.text,
        self.odSwitch.isOn ? ODSettingsLocalized(@"已开启") : ODSettingsLocalized(@"已关闭"));
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    self.iconBackground.frame = CGRectMake(16.0, (height - 29.0) / 2.0, 29.0, 29.0);
    self.iconView.frame = self.iconBackground.bounds;
    self.odSwitch.frame = CGRectMake(width - 16.0 - self.odSwitch.bounds.size.width,
                                     (height - self.odSwitch.bounds.size.height) / 2.0,
                                     self.odSwitch.bounds.size.width,
                                     self.odSwitch.bounds.size.height);
    CGFloat textWidth = width - 57.0 - 16.0 - self.odSwitch.bounds.size.width - 8.0;
    if (self.odSubtitleLabel.hidden) {
        self.odTitleLabel.frame = CGRectMake(57.0, (height - 22.0) / 2.0, textWidth, 22.0);
        self.odSubtitleLabel.frame = CGRectZero;
    } else {
        // Localized explanations can span two lines. Leave enough height for
        // both lines at the default Dynamic Type size; the old 32-point frame
        // fit only one and ended longer English descriptions in an ellipsis.
        self.odTitleLabel.frame = CGRectMake(57.0, 9.0, textWidth, 22.0);
        self.odSubtitleLabel.frame = CGRectMake(57.0, 31.0, textWidth, 42.0);
    }
}

@end

@interface ODSettingsLinkCell ()
@property (nonatomic, strong) UIView *iconBackground;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *odTitleLabel;
@property (nonatomic, strong) UILabel *odSubtitleLabel;
@property (nonatomic, strong) UILabel *odValueLabel;
@property (nonatomic, strong) UIImageView *chevronView;
@end

@implementation ODSettingsLinkCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        self.textLabel.hidden = YES;
        self.detailTextLabel.hidden = YES;
        UIImageView *iconView = nil;
        _iconBackground = ODSettingsMakeIconBackground(&iconView);
        _iconView = iconView;
        [self.contentView addSubview:_iconBackground];
        _odTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odTitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _odTitleLabel.textColor = [UIColor labelColor];
        [self.contentView addSubview:_odTitleLabel];
        _odSubtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odSubtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _odSubtitleLabel.textColor = [UIColor secondaryLabelColor];
        _odSubtitleLabel.numberOfLines = 2;
        [self.contentView addSubview:_odSubtitleLabel];
        _odValueLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odValueLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _odValueLabel.textColor = [UIColor secondaryLabelColor];
        _odValueLabel.textAlignment = NSTextAlignmentRight;
        [self.contentView addSubview:_odValueLabel];
        _chevronView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _chevronView.image = [UIImage systemImageNamed:@"chevron.right"];
        _chevronView.tintColor = [UIColor systemGray3Color];
        _chevronView.contentMode = UIViewContentModeCenter;
        [self.contentView addSubview:_chevronView];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    self.odTitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odTitle"] ?: @"");
    self.odSubtitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odSubtitle"] ?: @"");
    self.odSubtitleLabel.hidden = self.odSubtitleLabel.text.length == 0;
    self.odValueLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odValue"] ?: @"");
    self.odValueLabel.hidden = self.odValueLabel.text.length == 0;
    self.iconView.image = ODSettingsSymbol([specifier propertyForKey:@"odIcon"]);
    UIColor *color = [specifier propertyForKey:@"odIconColor"];
    self.iconBackground.backgroundColor = [color isKindOfClass:[UIColor class]]
        ? color : [UIColor systemGrayColor];
    BOOL disclosure = specifier && [specifier propertyForKey:@"odDisclosure"]
        ? [[specifier propertyForKey:@"odDisclosure"] boolValue] : YES;
    self.chevronView.hidden = !disclosure;
    self.selectionStyle = disclosure
        ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    // The custom chevron above replaces UIKit's accessory. A link specifier can
    // make Preferences install its own accessory as well; keeping both shrinks
    // contentView and renders two chevrons side by side on device.
    self.accessoryType = UITableViewCellAccessoryNone;
    self.accessoryView = nil;
    self.accessibilityLabel = ODSettingsLocalizedFormat(@"%@，%@，%@",
        self.odTitleLabel.text, self.odSubtitleLabel.text, self.odValueLabel.text);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    self.iconBackground.frame = CGRectMake(16.0, (height - 29.0) / 2.0, 29.0, 29.0);
    self.iconView.frame = self.iconBackground.bounds;

    CGFloat chevronWidth = self.chevronView.hidden ? 0.0 : 10.0;
    CGFloat chevronGap = self.chevronView.hidden ? 0.0 : 8.0;
    self.chevronView.frame = CGRectMake(width - 16.0 - 10.0, (height - 18.0) / 2.0,
                                        10.0, 18.0);
    CGFloat valueWidth = 0.0;
    if (!self.odValueLabel.hidden) {
        CGSize size = [self.odValueLabel sizeThatFits:CGSizeMake(width * 0.4, height)];
        valueWidth = MIN(size.width, width * 0.4);
        self.odValueLabel.frame = CGRectMake(width - 16.0 - chevronWidth - chevronGap
                                                - valueWidth,
                                             (height - 20.0) / 2.0, valueWidth, 20.0);
    } else {
        self.odValueLabel.frame = CGRectZero;
    }
    CGFloat rightInset = 16.0 + chevronWidth + chevronGap
        + (valueWidth > 0.0 ? valueWidth + 8.0 : 0.0);
    CGFloat textWidth = width - 57.0 - rightInset;
    if (self.odSubtitleLabel.hidden) {
        self.odTitleLabel.frame = CGRectMake(57.0, (height - 22.0) / 2.0, textWidth, 22.0);
        self.odSubtitleLabel.frame = CGRectZero;
    } else {
        self.odTitleLabel.frame = CGRectMake(57.0, 9.0, textWidth, 22.0);
        self.odSubtitleLabel.frame = CGRectMake(57.0, 31.0, textWidth, 42.0);
    }
}

@end

@interface ODSettingsCapabilityCell ()
@property (nonatomic, strong) UILabel *odTitleLabel;
@property (nonatomic, strong) UILabel *odSubtitleLabel;
@property (nonatomic, strong) ODSettingsPillLabel *statePill;
@end

@implementation ODSettingsCapabilityCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        self.detailTextLabel.hidden = YES;
        _odTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odTitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _odTitleLabel.textColor = [UIColor labelColor];
        [self.contentView addSubview:_odTitleLabel];
        _odSubtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odSubtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _odSubtitleLabel.textColor = [UIColor secondaryLabelColor];
        _odSubtitleLabel.numberOfLines = 2;
        [self.contentView addSubview:_odSubtitleLabel];
        _statePill = [[ODSettingsPillLabel alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:_statePill];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    self.odTitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odTitle"] ?: @"");
    self.odSubtitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odSubtitle"] ?: @"");
    self.statePill.text = ODSettingsLocalized([specifier propertyForKey:@"odStateTitle"] ?: @"");
    NSInteger rawState = [[specifier propertyForKey:@"odState"] integerValue];
    ODSettingsCapabilityState state = (ODSettingsCapabilityState)rawState;
    UIColor *color = ODSettingsStateColor(state);
    self.statePill.textColor = color;
    self.statePill.backgroundColor = [color colorWithAlphaComponent:0.14];
    self.accessibilityLabel = ODSettingsLocalizedFormat(@"%@，%@，%@",
        self.odTitleLabel.text, self.odSubtitleLabel.text, self.statePill.text);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    [self.statePill sizeToFit];
    CGSize pillSize = self.statePill.bounds.size;
    self.statePill.frame = CGRectMake(width - 16.0 - pillSize.width,
                                      (height - pillSize.height) / 2.0,
                                      pillSize.width, pillSize.height);
    CGFloat textWidth = width - 16.0 - 16.0 - pillSize.width - 8.0;
    self.odTitleLabel.frame = CGRectMake(16.0, 9.0, textWidth, 22.0);
    self.odSubtitleLabel.frame = CGRectMake(16.0, 31.0, textWidth, 30.0);
}

@end

@interface ODSettingsTokenCell ()
@property (nonatomic, strong, readwrite) UITextField *textField;
@property (nonatomic, strong) UIButton *eyeButton;
@property (nonatomic, assign) BOOL secureValue;
@end

@implementation ODSettingsTokenCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        self.detailTextLabel.hidden = YES;
        _textField = [[UITextField alloc] initWithFrame:CGRectZero];
        _textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _textField.autocorrectionType = UITextAutocorrectionTypeNo;
        _textField.spellCheckingType = UITextSpellCheckingTypeNo;
        _textField.secureTextEntry = YES;
        _textField.font = [UIFont monospacedSystemFontOfSize:17.0
                                                        weight:UIFontWeightRegular];
        _textField.textColor = [UIColor labelColor];
        [_textField addTarget:self action:@selector(od_textChanged)
            forControlEvents:UIControlEventEditingChanged];
        [self.contentView addSubview:_textField];
        _eyeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _eyeButton.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        [_eyeButton addTarget:self action:@selector(od_toggleSecure)
            forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_eyeButton];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    NSString *text = [specifier propertyForKey:@"odText"];
    if (![self.textField.text isEqualToString:text ?: @""]) {
        self.textField.text = text ?: @"";
    }
    id secure = [specifier propertyForKey:@"odSecure"];
    self.secureValue = secure ? [secure boolValue] : YES;
    self.textField.secureTextEntry = self.secureValue;
    self.textField.placeholder = ODSettingsLocalized([specifier propertyForKey:@"odPlaceholder"] ?: @"调试令牌");
    [self od_updateEye];
}

- (void)od_textChanged {
    id block = [self.specifier propertyForKey:@"odTextChanged"];
    if (block) {
        void (^changed)(NSString *) = block;
        changed(self.textField.text ?: @"");
    } else {
        [self.specifier setProperty:self.textField.text ?: @"" forKey:@"odText"];
    }
}

- (void)od_toggleSecure {
    self.secureValue = !self.secureValue;
    self.textField.secureTextEntry = self.secureValue;
    [self od_updateEye];
}

- (void)od_updateEye {
    NSString *symbol = self.secureValue ? @"eye.fill" : @"eye.slash.fill";
    [self.eyeButton setImage:[UIImage systemImageNamed:symbol]
                    forState:UIControlStateNormal];
    self.eyeButton.accessibilityLabel = self.secureValue ? ODSettingsLocalized(@"显示令牌")
                                                         : ODSettingsLocalized(@"隐藏令牌");
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    self.eyeButton.frame = CGRectMake(width - 16.0 - 32.0, (height - 32.0) / 2.0,
                                      32.0, 32.0);
    self.textField.frame = CGRectMake(16.0, 6.0,
                                      width - 16.0 - 16.0 - 32.0 - 8.0, height - 12.0);
}

@end

@interface ODSettingsHelpCell ()
@property (nonatomic, strong) UILabel *odTitleLabel;
@property (nonatomic, strong) UILabel *odBodyLabel;
@end

@implementation ODSettingsHelpCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        self.detailTextLabel.hidden = YES;
        _odTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odTitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        _odTitleLabel.textColor = [UIColor labelColor];
        _odTitleLabel.numberOfLines = 0;
        [self.contentView addSubview:_odTitleLabel];
        _odBodyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odBodyLabel.textColor = [UIColor secondaryLabelColor];
        _odBodyLabel.numberOfLines = 0;
        [self.contentView addSubview:_odBodyLabel];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    self.odTitleLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odTitle"] ?: @"");
    self.odTitleLabel.hidden = self.odTitleLabel.text.length == 0;
    self.odBodyLabel.text = ODSettingsLocalized([specifier propertyForKey:@"odBody"] ?: @"");
    if ([[specifier propertyForKey:@"odMonospace"] boolValue]) {
        self.odBodyLabel.font = [UIFont monospacedSystemFontOfSize:14.0
                                                            weight:UIFontWeightRegular];
    } else {
        self.odBodyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    }
    self.accessibilityLabel = ODSettingsLocalizedFormat(@"%@，%@",
        self.odTitleLabel.text, self.odBodyLabel.text);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    if (self.odTitleLabel.hidden) {
        self.odTitleLabel.frame = CGRectZero;
        self.odBodyLabel.frame = CGRectMake(16.0, 10.0, width - 32.0, height - 20.0);
    } else {
        self.odTitleLabel.frame = CGRectMake(16.0, 10.0, width - 32.0, 22.0);
        self.odBodyLabel.frame = CGRectMake(16.0, 36.0, width - 32.0, height - 46.0);
    }
}

@end

#pragma mark - 端口输入

@interface ODSettingsPortCell ()
@property (nonatomic, strong, readwrite) UITextField *textField;
@property (nonatomic, strong) UILabel *odTitleLabel;
@end

@implementation ODSettingsPortCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault
                reuseIdentifier:reuseIdentifier
                      specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        self.detailTextLabel.hidden = YES;
        _odTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _odTitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _odTitleLabel.textColor = [UIColor labelColor];
        _odTitleLabel.text = ODSettingsLocalized(@"监听端口");
        [self.contentView addSubview:_odTitleLabel];
        _textField = [[UITextField alloc] initWithFrame:CGRectZero];
        _textField.keyboardType = UIKeyboardTypeNumberPad;
        _textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _textField.autocorrectionType = UITextAutocorrectionTypeNo;
        _textField.font = [UIFont monospacedSystemFontOfSize:17.0
                                                        weight:UIFontWeightRegular];
        _textField.textColor = [UIColor labelColor];
        _textField.textAlignment = NSTextAlignmentRight;
        _textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        [_textField addTarget:self action:@selector(od_portChanged)
            forControlEvents:UIControlEventEditingChanged];
        [self.contentView addSubview:_textField];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    NSString *text = [specifier propertyForKey:@"odText"];
    if (![self.textField.text isEqualToString:text ?: @""]) {
        self.textField.text = text ?: @"";
    }
    self.textField.placeholder = [specifier propertyForKey:@"odPlaceholder"] ?: @"8090";
    self.textField.accessibilityLabel = ODSettingsLocalized(@"监听端口");
}

- (void)od_portChanged {
    id block = [self.specifier propertyForKey:@"odTextChanged"];
    if (block) {
        void (^changed)(NSString *) = block;
        changed(self.textField.text ?: @"");
    } else {
        [self.specifier setProperty:self.textField.text ?: @"" forKey:@"odText"];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    self.odTitleLabel.frame = CGRectMake(16.0, 0.0, width - 16.0 - 16.0 - 128.0, height);
    self.textField.frame = CGRectMake(width - 16.0 - 120.0, 6.0, 120.0, height - 12.0);
}

@end
