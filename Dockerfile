FROM cloudron/base:3.2.0@sha256:ba1d566164a67c266782545ea9809dc611c4152e27686fd14060332dd88263ea
# Reference: https://github.com/odoo/docker/blob/master/15.0/Dockerfile

RUN mkdir -p /app/code /app/pkg /app/data /app/code/auto/addons
WORKDIR /app/code

RUN apt-key del 656408E390CFB1F5
RUN apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv 656408E390CFB1F5
# PostgreSQL dropped focal from its main apt repository, packages now live in the archive.
RUN grep -rl 'apt.postgresql.org' /etc/apt/sources.list /etc/apt/sources.list.d | \
    xargs sed -i -E 's#https?://apt.postgresql.org#https://apt-archive.postgresql.org#'
RUN apt-get update && \
    apt-get install -y \
    python3-dev libxml2-dev libxslt1-dev libldap2-dev libsasl2-dev \
    libtiff5-dev libjpeg8-dev libopenjp2-7-dev zlib1g-dev libfreetype6-dev \
    liblcms2-dev libwebp-dev libharfbuzz-dev libfribidi-dev libxcb1-dev libpq-dev

RUN curl -o wkhtmltox.deb -sSL https://github.com/wkhtmltopdf/wkhtmltopdf/releases/download/0.12.5/wkhtmltox_0.12.5-1.focal_amd64.deb && \
    echo 'ae4e85641f004a2097621787bf4381e962fb91e1 wkhtmltox.deb' | sha1sum -c - && \
    apt-get install -y --no-install-recommends ./wkhtmltox.deb && \
    rm -f ./wkhtmltox.deb && \
    rm -rf /var/lib/apt/lists/* /var/cache/apt


RUN npm install -g rtlcss

COPY bin/* /usr/local/bin/

COPY lib/doodbalib /usr/local/lib/python3.8/dist-packages/doodbalib
COPY custom /app/code/custom
RUN chmod -R a+rx /usr/local/bin \
    && chmod -R a+rX /usr/local/lib/python3.8/dist-packages/doodbalib \
    && sync

# Install Odoo
# sync extra addons

ENV ODOO_VERSION=14.0
ENV ODOO_SOURCE=OCA/OCB
ENV ODOO_COMMIT=43f6e798a4c4a1743ca1244c4e95c82f0935438e
ENV DEPTH_DEFAULT=100
ENV DEPTH_MERGE=500
RUN git config --global user.email "$CLOUDRON_MAIL_SMTP_USERNAME"
RUN git config --global user.name "Cloudron service"

# RUN curl -L https://github.com/odoo/odoo/archive/${ODOO_COMMIT_HASH}.tar.gz | tar zx --strip-components 1 -C /app/code && \
# odoo/odoo 14.0 no longer receives security fixes: use OCB, pinned to a known commit.
# custom/patches/odoo holds fixes not merged in OCB 14.0 yet.
RUN git init -q /app/code/odoo && cd /app/code/odoo && \
    git remote add origin https://github.com/$ODOO_SOURCE.git && \
    git fetch -q --depth 1 origin $ODOO_COMMIT && \
    git checkout -q -b $ODOO_VERSION FETCH_HEAD && \
    git apply --verbose /app/code/custom/patches/odoo/*.patch
RUN pip3 install -e /app/code/odoo
RUN pip3 install wheel && \
    pip3 install -r https://raw.githubusercontent.com/$ODOO_SOURCE/$ODOO_COMMIT/requirements.txt && \
    pip3 install psycopg2==2.8.6 \
    && pip3 install git-aggregator \
    && (python3 -m compileall -q /usr/local/lib/python3.8/ || true)

# Patch Odoo to prevent connecting to the default database named 'postgres' every now and then.
RUN  sed -i.bak "760i\    to = tools.config['db_name']" /app/code/odoo/odoo/sql_db.py

# Properly map the LDAP attribute 'displayname' instead of 'cn' to the display name of the logged in user.
RUN  sed -i.bak "181s/'cn'/'displayname'/" /app/code/odoo/addons/auth_ldap/models/res_company_ldap.py

RUN rm -rf /var/log/nginx && mkdir /run/nginx && ln -s /run/nginx /var/log/nginx

# Copy entrypoint script and Odoo configuration file
ADD start.sh odoo.conf.sample nginx.conf /app/pkg/


WORKDIR /app/code/custom/src
RUN gitaggregate -c /app/code/custom/src/repos.yaml --expand-env -j 8
RUN /app/code/custom/build.d/110-addons-link
# pip 20.0 from focal cannot install manylinux_2_x wheels. The legacy resolver is needed because
# the pinned Odoo requirements conflict with some of the extra dependencies.
RUN pip3 install pip==20.3.4 && PIP_USE_DEPRECATED=legacy-resolver /app/code/custom/build.d/200-dependencies
# delivery_roulier_dpd_fr needs the dpd_fr carrier, which no roulier release on PyPI provides.
# Its type hints need Python 3.10: the patch only rewrites them for Python 3.8.
ENV ROULIER_COMMIT=b7de7f803694680f5516d5217050901f1f9cfa33
RUN git init -q /tmp/roulier && cd /tmp/roulier && \
    git fetch -q --depth 1 https://github.com/akretion/roulier.git $ROULIER_COMMIT && \
    git checkout -q FETCH_HEAD && \
    git apply --verbose /app/code/custom/patches/roulier/*.patch && \
    pip3 install --no-deps . && \
    cd / && rm -rf /tmp/roulier && \
    python3 -c "from roulier import roulier; assert {'dpd_fr', 'chronopost_fr'} <= set(roulier.get_carriers_action_available())"
RUN /app/code/custom/build.d/400-clean
RUN /app/code/custom/build.d/900-dependencies-cleanup

RUN mkdir -p /app/data/odoo/filestore /app/data/odoo/addons && \
    chown -R cloudron:cloudron /app/data

CMD [ "/app/pkg/start.sh" ]
