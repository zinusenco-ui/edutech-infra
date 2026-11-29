# Portail web éducatif (statique)
FROM nginx:1.27-alpine
RUN rm -f /etc/nginx/conf.d/default.conf
COPY nginx-portail.conf /etc/nginx/conf.d/portail.conf
COPY site/ /usr/share/nginx/html/
EXPOSE 80
