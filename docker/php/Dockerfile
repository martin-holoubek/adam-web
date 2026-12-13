# Local development image for the website (Drupal 11).
#
# Mirrors common shared hosting (tested with Webglobe Webhosting Ultra): Apache
# with .htaccess support and PHP 8.5 with the extensions Drupal needs there.
# Based on the official Drupal image recipe:
# https://github.com/docker-library/drupal/blob/master/11.4/php8.5/apache-trixie/Dockerfile

FROM php:8.5.12-apache-trixie

# PHP extensions: gd (with AVIF/WebP for image styles), pdo_mysql, zip, intl and
# APCu are all available on the hosting as well.
RUN set -eux; \
	a2enmod expires headers rewrite; \
	\
	savedAptMark="$(apt-mark showmanual)"; \
	\
	apt-get update; \
	apt-get install -y --no-install-recommends \
		libavif-dev \
		libfreetype6-dev \
		libicu-dev \
		libjpeg-dev \
		libpng-dev \
		libwebp-dev \
		libzip-dev \
	; \
	\
	docker-php-ext-configure gd \
		--with-avif \
		--with-freetype \
		--with-jpeg=/usr \
		--with-webp \
	; \
	docker-php-ext-install -j "$(nproc)" \
		gd \
		intl \
		pdo_mysql \
		zip \
	; \
	pecl install apcu-5.1.28; \
	docker-php-ext-enable apcu; \
	rm -rf /tmp/pear; \
	\
	# Keep only the runtime libraries the compiled extensions link against.
	apt-mark auto '.*' > /dev/null; \
	apt-mark manual $savedAptMark; \
	ldd "$(php -r 'echo ini_get("extension_dir");')"/*.so \
		| awk '/=>/ { so = $(NF-1); if (index(so, "/usr/local/") == 1) { next }; gsub("^/(usr/)?", "", so); printf "*%s\n", so }' \
		| sort -u \
		| xargs -r dpkg-query -S \
		| cut -d: -f1 \
		| sort -u \
		| xargs -rt apt-mark manual; \
	\
	apt-get purge -y --auto-remove -o APT::AutoRemove::RecommendsImportant=false; \
	\
	# Tools for Composer (git, unzip) and Drush (database client).
	apt-get install -y --no-install-recommends \
		git \
		mariadb-client \
		unzip \
	; \
	rm -rf /var/lib/apt/lists/*

COPY docker/php/php.ini /usr/local/etc/php/conf.d/zz-site.ini

# Serve the Drupal document root (web/) of the bind-mounted project.
ENV APACHE_DOCUMENT_ROOT=/var/www/html/web
RUN set -eux; \
	sed -ri -e 's!/var/www/html!${APACHE_DOCUMENT_ROOT}!g' /etc/apache2/sites-available/*.conf; \
	sed -ri -e 's!/var/www/!${APACHE_DOCUMENT_ROOT}!g' /etc/apache2/apache2.conf /etc/apache2/conf-available/*.conf

COPY --from=composer:2.11.2 /usr/bin/composer /usr/local/bin/composer

# PHP mail() goes to Mailpit through its sendmail replacement (see php.ini), so
# Drupal keeps the same mail plugin (php_mail) as on the hosting.
COPY --from=axllent/mailpit:v1.33.1 /mailpit /usr/local/bin/mailpit

ENV COMPOSER_ALLOW_SUPERUSER=1 \
	PATH=/var/www/html/vendor/bin:${PATH}

WORKDIR /var/www/html
