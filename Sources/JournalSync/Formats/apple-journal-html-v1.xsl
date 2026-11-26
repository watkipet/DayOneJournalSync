<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
  <xsl:output method="xml" encoding="UTF-8"/>
  <xsl:template match="/htmlEntries">
    <appleEntries>
      <xsl:for-each select="file">
        <xsl:variable name="date" select="(.//*[contains(concat(' ', normalize-space(@class), ' '), ' pageHeader ')])[1]"/>
        <xsl:variable name="title" select="(.//*[contains(concat(' ', normalize-space(@class), ' '), ' title ')])[1]"/>
        <xsl:variable name="body" select=".//*[contains(concat(' ', normalize-space(@class), ' '), ' bodyText ')]"/>
        <xsl:if test="$date or $title or $body">
          <entry filename="{@filename}" dateLabel="{normalize-space($date)}">
            <xsl:if test="normalize-space($title) != ''"><title><xsl:value-of select="normalize-space($title)"/></title></xsl:if>
            <message><xsl:for-each select="$body">
              <xsl:apply-templates select="node()" mode="body"/>
              <xsl:if test="position() != last()"><xsl:text>&#10;</xsl:text></xsl:if>
            </xsl:for-each></message>
            <native format="apple-journal-html-sha256"><xsl:value-of select="@sha256"/></native>
          </entry>
        </xsl:if>
      </xsl:for-each>
    </appleEntries>
  </xsl:template>
  <xsl:template match="text()[not(normalize-space()) and contains(., '&#10;')]" mode="body"/>

  <xsl:template match="*[local-name() = 'br']" mode="body"><xsl:text>&#10;</xsl:text></xsl:template>
  <xsl:template match="*[local-name() = 'p' or local-name() = 'li' or local-name() = 'div']" mode="body">
    <xsl:apply-templates mode="body"/><xsl:text>&#10;</xsl:text>
  </xsl:template>
</xsl:stylesheet>
