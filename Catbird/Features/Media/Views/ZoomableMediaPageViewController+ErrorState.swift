#if os(iOS)
  import UIKit

  // MARK: - Error Recovery UI

  extension ZoomableMediaPageViewController {
    func setupErrorStateViews() {
      setupCenteredErrorContainer()
      setupCompactRetryButton()
      updateErrorStateUI()
    }

    private func setupCenteredErrorContainer() {
      errorContainerView.axis = .vertical
      errorContainerView.alignment = .center
      errorContainerView.spacing = Space.md
      errorContainerView.isHidden = true
      errorContainerView.overrideUserInterfaceStyle = .dark
      errorContainerView.translatesAutoresizingMaskIntoConstraints = false

      let iconConfig = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)
      errorIconView.image = UIImage(systemName: "photo.badge.exclamationmark", withConfiguration: iconConfig)
      errorIconView.tintColor = UIColor(viewerTheme.text(.secondary))
      errorIconView.contentMode = .scaleAspectFit
      errorIconView.isAccessibilityElement = false

      errorMessageLabel.text = String(
        localized: "Couldn't load image",
        comment: "Error message shown in the fullscreen image viewer when an image fails to download"
      )
      errorMessageLabel.textColor = UIColor(viewerTheme.text(.secondary))
      errorMessageLabel.textAlignment = .center
      errorMessageLabel.numberOfLines = 0
      errorMessageLabel.adjustsFontForContentSizeCategory = true

      configureRetryButton(
        retryButton,
        accessibilityLabel: String(
          localized: "Retry loading image",
          comment: "Accessibility label for the Retry button when a fullscreen image fails to load"
        ),
        accessibilityIdentifier: "mediaViewer.retryButton"
      )

      errorContainerView.addArrangedSubview(errorIconView)
      errorContainerView.addArrangedSubview(errorMessageLabel)
      errorContainerView.addArrangedSubview(retryButton)
      view.addSubview(errorContainerView)

      NSLayoutConstraint.activate([
        errorContainerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        errorContainerView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        errorContainerView.leadingAnchor.constraint(
          greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor,
          constant: Space.xl
        ),
        errorContainerView.trailingAnchor.constraint(
          lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor,
          constant: -Space.xl
        )
      ])
    }

    private func setupCompactRetryButton() {
      configureRetryButton(
        compactRetryButton,
        accessibilityLabel: String(
          localized: "Retry loading full-resolution image",
          comment: "Accessibility label for the compact Retry pill shown over a placeholder image"
        ),
        accessibilityIdentifier: "mediaViewer.compactRetryButton"
      )
      compactRetryButton.isHidden = true
      view.addSubview(compactRetryButton)

      NSLayoutConstraint.activate([
        compactRetryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        compactRetryButton.bottomAnchor.constraint(
          equalTo: view.safeAreaLayoutGuide.bottomAnchor,
          constant: -Space.md
        )
      ])
    }

    private func configureRetryButton(
      _ button: UIButton,
      accessibilityLabel: String,
      accessibilityIdentifier: String
    ) {
      var config = UIButton.Configuration.filled()
      config.baseBackgroundColor = UIColor(viewerTheme.surface(.elevated)).withAlphaComponent(0.92)
      config.baseForegroundColor = UIColor(viewerTheme.text(.primary))
      config.background.strokeColor = UIColor(viewerTheme.border(.prominent))
      config.background.strokeWidth = 1
      config.cornerStyle = .capsule
      config.contentInsets = NSDirectionalEdgeInsets(
        top: Space.sm,
        leading: Space.lg,
        bottom: Space.sm,
        trailing: Space.lg
      )
      config.image = UIImage(systemName: "arrow.clockwise")
      config.imagePadding = Space.xs
      config.title = String(
        localized: "Retry",
        comment: "Button label to retry downloading a failed image in the fullscreen media viewer"
      )
      button.configuration = config
      button.overrideUserInterfaceStyle = .dark
      button.translatesAutoresizingMaskIntoConstraints = false
      button.accessibilityLabel = accessibilityLabel
      button.accessibilityIdentifier = accessibilityIdentifier
      button.addTarget(self, action: #selector(retryLoad), for: .touchUpInside)

      NSLayoutConstraint.activate([
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: ControlHeight.minHitTarget),
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: ControlHeight.minHitTarget)
      ])
    }

    func applyErrorTypography() {
      errorMessageLabel.font = AppUIFont.font(
        fontManager,
        size: 15,
        weight: .medium,
        textStyle: .subheadline
      )
      let buttonFont = AppUIFont.font(fontManager, size: 15, weight: .semibold, textStyle: .subheadline)
      for button in [retryButton, compactRetryButton] {
        if var config = button.configuration {
          config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = buttonFont
            return outgoing
          }
          button.configuration = config
        }
      }
    }

    func updateErrorStateUI() {
      guard isViewLoaded else { return }
      let isFailed = loadState == .failed
      let hasDisplayedImage = imageView.image != nil
      errorContainerView.isHidden = !(isFailed && !hasDisplayedImage)
      compactRetryButton.isHidden = !(isFailed && hasDisplayedImage)
    }
  }
#endif
